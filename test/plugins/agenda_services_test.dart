// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/agenda_services_test.dart
//
// 日程与待办对迷你应用开放：示例应用「借还登记」（miniapps/examples/loans）把自己的事列进去、改考试的
// 标题；用能力添加、修改，只碰得到自己加的；用户勾选了它知道；它公开的动作做完交回结果。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agenda/repeat.dart' show AfterDone;
import 'package:rucgo/capabilities/campus/agenda.dart';
import 'package:rucgo/capabilities/campus/common.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/exports.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/events/event_log.dart';
import 'package:rucgo/events/event_observer.dart';
import 'package:rucgo/miniapp/exports.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/app_agenda.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/capabilities.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';

import '../miniapp/example_apps.dart';

final _day = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day + 1);
final _range = (from: _day, to: _day);

class _Caller implements CapabilityCaller {
  const _Caller(this.id);

  @override
  final String id;
  @override
  String get name => '借还登记';
  @override
  Set<String> get scopes => const {'agenda'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

class _Disk implements SnapshotStore {
  final saved = <String, Object?>{};

  @override
  Future<Cached<Object?>?> read(String key) async =>
      saved.containsKey(key) ? Cached(value: jsonDecode(jsonEncode(saved[key])), fetchedAt: DateTime.now()) : null;
  @override
  Future<void> write(String key, Object? body, {required DateTime at}) async => saved[key] = body;
  @override
  Future<void> remove(String key) async => saved.remove(key);
  @override
  Future<void> clear() async => saved.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late EventLog log;
  final arrived = <Set<String>>[];

  /// 还在写盘的，删临时目录之前要等它们。
  final writing = <Future<void>>[];

  ProviderContainer open([List<Override> more = const []]) {
    final c = ProviderContainer(
      retry: (_, _) => null,
      observers: [EventObserver(log, arrived: (_, kinds) async => arrived.add(kinds), track: writing.add)],
      overrides: [
        ...more,
        todoSourcesProvider.overrideWithValue(const []),
        storedTermProvider.overrideWith((ref) async => null),
        scheduleCoursesProvider.overrideWith((ref) async => const {}),
        myReservationsProvider.overrideWith((ref) async => const []),
        examsProvider.overrideWith((ref) async => [
              (
                const ExamBatch(id: '1', term: '2026-2027-1', name: '期末考试', note: ''),
                [Exam(course: '数据库系统', time: '${ymd(_day)} 09:00-11:00', room: '明德楼0302', seat: null, session: '1', weekday: _day.weekday, className: null, conflict: false)],
              ),
            ]),
        scheduleRangeProvider.overrideWith((ref, range) async => [
              ScheduleDay(day: _day, events: [
                ScheduleEvent(
                  title: '并行计算01班', location: '教一1302', note: '', category: '课表',
                  categoryId: ScheduleEvent.courseCategory,
                  from: _day.add(const Duration(hours: 14)), to: _day.add(const Duration(hours: 16)),
                ),
              ]),
            ]),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> save(List<Object?> loans) => CallerStores(() async => Directory('${dir.path}/capabilities'))
      .write(loansApp.caller, (m) => m['loans'] = loans);

  Map<String, Object?> loan({String meet = ''}) =>
      {'id': '7', 'what': '相机', 'to': '学生会', 'due': ymd(_day), 'meet': meet, 'returned': false};

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 100; i++) {
      if (ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('等了 5 秒还没变');
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agenda-services');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    log = EventLog(() async => dir);
    arrived.clear();
    UserApps.installed = const [];
    await allowExamples();
  });

  tearDown(() async {
    UserApps.installed = const [];
    // 上一条里还在等的不要拖着下一条。
    MiniAppHookCalls.drop(loansApp.caller);
    MiniAppHosts.stopAll();
    await pumpEventQueue();
    await Future.wait(writing);
    writing.clear();
    await dir.delete(recursive: true);
  });

  test('应用列的待办与日程进汇总，改的考试标题注明是谁改的；停用就都没了', () async {
    await save([loan(meet: '${ymd(_day)}T18:00')]);
    UserApps.installed = const [loansApp];
    final c = open();
    await c.read(agendaChangeProvider)([const AddTodo('交表')]);
    c.listen(agendaTodosProvider, (_, _) {});
    c.listen(agendaOthersProvider(_range), (_, _) {});
    List<AgendaTodo> todos() => c.read(agendaTodosProvider).open;
    List<AgendaEvent> events() => c.read(agendaOthersProvider(_range)).events;

    await until(() => todos().length == 2 && events().length == 2 && events().first.change != null);
    final listed = todos().first;
    expect((listed.id, listed.title, listed.source, listed.open), ('app:loans:7', '归还相机', 'app:loans', 'app:loans'));
    expect(listed.due!.day, _day);
    expect(listed.can, {AgendaCan.hide});
    final [exam, meet] = events();
    expect((exam.title, exam.source, exam.place), ('数据库系统（带上相机）', AgendaSource.exams, '明德楼0302'));
    expect((exam.change!.app, exam.change!.before.title), ('app:loans', '数据库系统'));
    expect((meet.title, meet.start, meet.place), ('归还相机', _day.add(const Duration(hours: 18)), '学生会'));

    // 用户隐藏应用列的一件，撤销后回来。
    final hidden = await c.read(agendaChangeProvider)([HideItem(listed.id)]);
    await until(() => todos().length == 1);
    await c.read(agendaChangeProvider)(hidden.undo);
    await until(() => todos().length == 2);

    // 只读一次的地方（Remi、别的应用）等应用算完。
    expect((await readAgendaTodos(open())).open.map((t) => t.title), ['归还相机']);

    await PluginSwitches.set(loansApp.caller, false);
    addTearDown(() => PluginSwitches.set(loansApp.caller, true));
    await until(() => todos().length == 1 && events().length == 1);
    expect(events().single.title, '数据库系统');
  });

  test('应用列的存一份给提醒、小组件、系统日历；算不出来照上次的，停用就没了', () async {
    await save([loan(meet: '${ymd(_day)}T18:00')]);
    UserApps.installed = const [loansApp];
    final disk = _Disk();
    ProviderContainer again() => open([snapshotStoreProvider.overrideWithValue(disk)]);
    (List<String>, List<String>) read(ProviderContainer c) {
      final stored = c.read(storedAgendaProvider).value;
      return (
        [for (final t in stored?.todos ?? const <AgendaTodo>[]) t.title],
        [for (final e in stored?.events(_day, _day) ?? const <AgendaEvent>[]) '${e.title} ${e.start.hour} ${e.place}'],
      );
    }

    final c = again();
    await keepStoredAgenda(c);
    keepAppAgenda(c);
    // 两样各算各的，机器慢时先到一样。
    await until(() => read(c).$1.isNotEmpty && read(c).$2.isNotEmpty);
    expect(read(c).$1, ['归还相机']);
    expect(read(c).$2, ['归还相机 18 学生会']);
    final todo = c.read(storedAgendaProvider).requireValue.todos.single;
    expect((todo.id, todo.due!.day, todo.open), ('app:loans:7', _day, 'app:loans'));
    await until(() => disk.saved.isNotEmpty);

    final hidden = await c.read(agendaChangeProvider)([HideItem(todo.id)]);
    await until(() => read(c).$1.isEmpty);
    await c.read(agendaChangeProvider)(hidden.undo);

    // 后台另起的一份：应用还没跑，读存着的就有。
    final next = again();
    await keepStoredAgenda(next);
    expect(read(next).$2, ['归还相机 18 学生会']);

    // 应用跑不起来：照上次的。
    final broken = again();
    broken.read(pluginKernelProvider);
    await pluginsSettled(broken.read(pluginKernelProvider));
    await broken.read(pluginKernelProvider).uninstall(loansApp.caller);
    await broken.read(appAgendaProvider.notifier).refresh();
    await keepStoredAgenda(broken);
    expect(read(broken).$1, ['归还相机']);

    await PluginSwitches.set(loansApp.caller, false);
    addTearDown(() => PluginSwitches.set(loansApp.caller, true));
    await until(() => read(c).$1.isEmpty && read(c).$2.isEmpty);
    await until(() => (disk.saved.values.single! as Map)['data'].isEmpty as bool);
  });

  test('能力：读到全部，只改得了自己加的；用户勾选、恢复、删除它都收得到', () async {
    final c = open();
    final registry = CapabilityRegistry(agendaCapabilities(CampusData(() async => c), log));
    const me = _Caller('app:loans'), other = _Caller('app:other');
    Future<dynamic> call(String name, Map<String, Object?> args, [CapabilityCaller by = me]) =>
        registry.call('agenda.$name@1', args, by);
    Matcher fails(String code) => throwsA(isA<CapabilityError>().having((e) => e.code, 'code', code));

    c.listen(agendaBookProvider, (_, _) {});
    final mine = (await c.read(agendaChangeProvider)([
      AddTodo('交表', note: '私人备注', origin: const TodoOrigin(kind: 'mail', quote: '请在周五前交表', from: '李老师')),
    ])).added.single;
    final id = (await call('todos.add', {'title': ' 找出相机 ', 'due': '${ymd(_day)}T12:00', 'note': '在柜子里'}))['id'] as String;

    final got = await call('todos.list', {});
    expect(got['failed'], isEmpty);
    expect([for (final t in got['todos']) (t['title'], t['due'], t['mine'], t['note'])], [
      ('找出相机', '${ymd(_day)}T12:00:00', true, '在柜子里'),
      ('交表', null, false, null),
    ]);
    expect('$got', isNot(contains('李老师')));
    expect('$got', isNot(contains('请在周五前')));

    await expectLater(call('todos.update', {'id': mine, 'title': '改掉'}), fails(CapabilityError.invalid));
    await expectLater(call('todos.remove', {'id': id}, other), fails(CapabilityError.invalid));
    await expectLater(call('todos.add', {'title': '  '}), fails(CapabilityError.invalid));
    await expectLater(call('todos.add', {'title': 'x', 'due': '明天'}), fails(CapabilityError.invalid));
    await call('todos.update', {'id': id, 'title': '找出相机和电池', 'due': null});
    expect((await call('todos.list', {}))['todos'].map((t) => (t['title'], t['due'])), contains(('找出相机和电池', null)));

    expect(await call('todos.events', {}), {'events': isEmpty, 'latest': 0});
    await c.read(agendaChangeProvider)([CompleteTodo(id), CompleteTodo(mine)]);
    await c.read(agendaChangeProvider)([ReopenTodo(id)]);
    await c.read(agendaChangeProvider)([RemoveItem(id)]);
    await pumpEventQueue();
    await until(() => arrived.length == 3);
    expect(arrived, everyElement({EventKinds.todo}));
    final seen = await call('todos.events', {'after': 0});
    expect([for (final e in seen['events']) (e['todoId'], e['status'])], [(id, 'done'), (id, 'open'), (id, 'removed')]);
    expect('$seen', isNot(contains('app:loans')));
    expect((await call('todos.events', {'after': 0}, other))['events'], isEmpty);
    await expectLater(call('todos.complete', {'id': id}), fails(CapabilityError.invalid));

    final event = (await call('events.add', {'title': '归还相机', 'start': '${ymd(_day)}T18:00', 'place': '学生会'}))['id'];
    final day = await call('events.list', {'from': ymd(_day), 'days': 1});
    expect(day['failed'], isEmpty);
    expect([for (final e in day['events']) (e['title'], e['kind'], e['mine'], (e['end'] as String).substring(11))], [
      ('数据库系统', 'exam', false, '11:00:00'),
      ('并行计算01班', 'course', false, '16:00:00'),
      ('归还相机', 'other', true, '19:00:00'),
    ]);
    await call('events.update', {'id': event, 'start': ymd(_day), 'allDay': true});
    final whole = (await call('events.list', {'from': ymd(_day), 'days': 1}))['events'].firstWhere((e) => e['mine'] == true);
    expect((whole['start'], whole['end'], whole['allDay']), (ymd(_day), ymd(_day), true));
    await call('events.remove', {'id': event});
    expect(c.read(agendaBookProvider).requireValue.events, isEmpty);
  });

  test('用户把应用加的待办改成重复的以后，应用仍能改、标完成、移除', () async {
    final c = open();
    final registry = CapabilityRegistry(agendaCapabilities(CampusData(() async => c), log));
    const me = _Caller('app:loans');
    c.listen(agendaBookProvider, (_, _) {});
    final id = (await registry.call('agenda.todos.add@1', {'title': '充电', 'due': ymd(_day)}, me) as Map)['id'] as String;
    await c.read(agendaChangeProvider)([RescheduleTodo(id, const AfterDone(7))]);
    await registry.call('agenda.todos.update@1', {'id': id, 'title': '给相机充电'}, me);
    expect(c.read(agendaBookProvider).requireValue.todoOf(id)!.title, '给相机充电');
    await registry.call('agenda.todos.complete@1', {'id': id}, me);
    await until(() => arrived.isNotEmpty);
    final seen = await registry.call('agenda.todos.events@1', {'after': 0}, me) as Map;
    expect([for (final e in seen['events'] as List) (e['todoId'], e['status'])], [(id, 'done')]);
    await registry.call('agenda.todos.remove@1', {'id': id}, me);
    expect(c.read(agendaBookProvider).requireValue.todos, isEmpty);
  });

  test('公开的动作做完交回结果，做不成说原因；停用了的叫不到', () async {
    await save([loan(), {...loan(), 'id': '8', 'what': '三脚架'}]);
    UserApps.installed = const [loansApp];
    final c = open();
    final actions = MiniAppActions(() => c.read(capabilityRegistryProvider));
    final done = await actions.run('loans', 'markReturned', {'what': '相机'});
    expect(done.known, isTrue);
    expect(done.result, {'left': 1});
    await expectLater(
      actions.run('loans', 'markReturned', {'what': '相机'}),
      throwsA(isA<AppActionFailed>().having((e) => e.message, 'message', '没有借来的「相机」')),
    );
    final source = miniAppSource(() => c.read(capabilityRegistryProvider));
    expect([for (final a in await source.apps()) a.id], contains('loans'));
    await PluginSwitches.set(loansApp.caller, false);
    addTearDown(() => PluginSwitches.set(loansApp.caller, true));
    expect([for (final a in await source.apps()) a.id], isNot(contains('loans')));
    await expectLater(actions.run('loans', 'markReturned', {'what': '三脚架'}), throwsA(isA<AppActionFailed>()));
  });
}
