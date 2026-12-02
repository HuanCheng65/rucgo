import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_runner.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/views.dart' show SpacePlatform;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tasks.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/assistant/action_cards.dart' show classTriggerText, taskRows;
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/tasks_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/reminders.dart';
import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

/// 原型里的时刻：12月2日（周三）16:42，约的是 12月4日（周五）。
final _now = DateTime(2026, 12, 2, 16, 42);
final _day = DateTime(2026, 12, 4);

Venue _venue(String name, int order) => Venue(
      site: librarySite,
      id: 'v$order',
      name: name,
      floors: 4,
      opensAt: const Duration(hours: 8),
      closesAt: const Duration(hours: 22),
      order: order,
      campusId: '',
    );

final _mingde = _venue('明德楼', 0);
final _library = _venue('新图书馆', 1);

Room _room(Venue venue, String name, {Duration? freeFrom, Duration? freeTo}) => Room(
      type: RoomType(venue: venue, id: 't${venue.order}', name: '研讨间', order: 0),
      id: 'r-$name',
      name: name,
      address: '',
      floor: '3',
      capacity: 6,
      policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 3),
      availability: DayAvailability(
        date: _day,
        opensAt: const Duration(hours: 8),
        closesAt: const Duration(hours: 22),
        slice: const Duration(minutes: 30),
        blocked: freeFrom == null
            ? const [(from: Duration(hours: 8), to: Duration(hours: 22))]
            : [(from: const Duration(hours: 8), to: freeFrom), (from: freeTo!, to: const Duration(hours: 22))],
      ),
    );

class _Spaces {
  List<Room> mingde = [_room(_mingde, '305')];
  List<Room> library = [_room(_library, '研讨间 B')];
  List<Reservation> records = [];
  final booked = <String>[];
  final cancelled = <String>[];

  FakeData data() => FakeData(
        level: () async => StudyLevel.undergraduate,
        reservationList: () async => records,
        catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_mingde, _library])], failures: const {}),
        onRoomTypes: (v) async => [RoomType(venue: v, id: 't${v.order}', name: '研讨间', order: 0)],
        onOpenDates: (_) async => [_now, _day],
        onRooms: (type, _) async => type.venue == _mingde ? mingde : library,
        resources: () async => const [],
        orders: () async => const [],
        onSchedule: (_, _) async => const [],
        onUseTypes: (_) async => const [UseType(id: 'u1', name: '讨论', order: 0)],
        onExtraFields: (_) async => const [],
        onRoomForm: (_) async => (useTypes: const [UseType(id: 'u1', name: '讨论', order: 0)], extraFields: const <ExtraField>[]),
        onBookingUser: (site, n) async => BookingUser(username: n, fullName: '同学', id: 'id-$n'),
        onBookRoom: (room, d, from, to, _, _, _) async {
          booked.add('${room.name} ${from.inHours}-${to.inHours}');
          records = [
            ...records,
            Reservation(site: librarySite, id: 'n${booked.length}', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '', signText: ''),
          ];
        },
        onCancelReservation: (r) async {
          cancelled.add(r.id);
          records = [for (final x in records) if (x.id != r.id) x];
        },
      );
}

class _Fixed extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );

  @override
  Future<void> save(AssistantConfig config) async => state = AsyncData(config);
}

final _nav = TodayNav(openCard: () {}, openTimetable: () {});

const _scopeArgs = {
  'kind': 'book',
  'platform': '空间预约',
  'places': ['明德楼'],
  'dates': ['2026-12-04'],
  'from': '14:00',
  'to': '18:00',
  'minutes': 120,
  'participants': ['2023000001', '2023000002'],
  'purpose': '讨论',
};

/// 建好的任务（原型第 1 屏建下的那个）。
AgentTask _task() => AgentTask(
      id: '1764664920000',
      name: '明德楼研讨室空位预约',
      created: DateTime(2026, 12, 2, 10, 2),
      action: TaskAction.auto,
      check: const TaskCheck(tool: 'space_search', args: {'date': '2026-12-04', 'from': '14:00', 'to': '18:00', 'kind': '研讨'}),
      scope: BookScope(
        places: const ['明德楼'],
        dates: [_day],
        from: const Duration(hours: 14),
        to: const Duration(hours: 18),
        minutes: 120,
        participants: const ['2023000001', '2023000002'],
        purpose: '讨论',
        uses: 1,
      ),
      until: DateTime(2026, 12, 4, 12),
      usesLeft: 1,
    );

/// 在 [at] 这一刻后台跑一遍。
Future<List<TaskNotice>> _run(TaskStore store, _Spaces spaces, DateTime at) async {
  final notices = <TaskNotice>[];
  await TaskRunner(TaskEnv(
    store: store,
    context: () => ToolContext(data: spaces.data(), refs: RefTable(), now: at, tasks: store),
    campusSearch: () => throw StateError('不该用到'),
    notify: (n) async => notices.add(n),
    budget: _NoBudget(),
    review: (_, _) => throw StateError('不该调模型'),
    now: () => at,
    l10n: lookupL10n(const Locale('zh')),
    classEnd: (_) async => null,
    quietInClass: () => true,
    classes: () async => null,
    pendingNotices: () async => const [],
    cancelNotice: (_) => throw StateError('不该撤通知'),
    wakeAt: (_) => throw StateError('不该排叫醒'),
  )).runAll();
  return notices;
}

class _NoBudget implements TaskBudget {
  @override
  Future<bool> available(DateTime now) async => false;

  @override
  Future<void> spend(DateTime now) => throw StateError('不该扣额度');
}

Future<void> _show(WidgetTester tester, Widget page,
    {required _Spaces spaces, required TaskStore store, ScriptedModel? model, FixedAuthSettings? auth}) async {
  tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final prefs = MemoryPrefs();
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(prefs),
      reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => null)),
      taskStoreProvider.overrideWithValue(store),
      assistantClockProvider.overrideWithValue(() => _now),
      assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
      conversationLogProvider.overrideWithValue(InMemoryConversationLog()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      authSettingsProvider.overrideWith(() => auth ?? FixedAuthSettings()),
      checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
      assistantConfigProvider.overrideWith(_Fixed.new),
      voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
      assistantDataProvider.overrideWithValue((_) => spaces.data()),
      siteDirectoryProvider.overrideWith((ref) async => testDirectory),
      if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
      modelListProvider.overrideWithValue((_) async => throw const LlmError('offline')),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  test('相对课表的时刻写成人话', () async {
    await initializeDateFormatting();
    final zh = lookupL10n(const Locale('zh'));
    final en = lookupL10n(const Locale('en'));
    const every = ClassTrigger(after: false, minutes: 10);
    const firstWed = ClassTrigger(after: false, minutes: 0, weekday: 3, first: true);
    const course = ClassTrigger(after: true, minutes: 5, course: '数据结构');
    expect([for (final t in [every, firstWed, course]) classTriggerText(zh, t)], ['每节课上课前 10 分钟', '每周三第一节课上课前', '「数据结构」下课后 5 分钟']);
    expect(classTriggerText(en, every), '10 minutes before every class');
  });

  test('成长空间任务的授权一行写明约下后交申请表、撤不回', () {
    final zh = lookupL10n(const Locale('zh'));
    final task = AgentTask(
      id: '1',
      name: '立德公寓研讨室预约',
      created: DateTime(2026, 12, 2),
      action: TaskAction.auto,
      check: const TaskCheck(tool: 'space_search', args: {}),
      scope: BookScope(
        places: const ['立德公寓'],
        dates: [DateTime(2026, 12, 4)],
        from: const Duration(hours: 20),
        to: const Duration(hours: 23),
        minutes: 120,
        participants: const [],
        purpose: null,
        uses: 1,
        platform: SpacePlatform.community,
      ),
      usesLeft: 1,
    );
    expect(taskRows(zh, task)[2].note, '约下后提交申请表，提交后不能撤回');
  });

  testWidgets('建任务（原型第 1 屏）：先查一次均已约满，再建；卡上四行与「修改」「删除任务」', (tester) async {
    final spaces = _Spaces();
    final store = MemoryTaskStore();
    final model = ScriptedModel([
      [calls([('c1', 'space_search', {'date': '2026-12-04', 'from': '14:00', 'to': '18:00', 'kind': '研讨'})])],
      [
        calls([
          (
            'c2',
            'task_create',
            {
              'name': '明德楼研讨室空位预约',
              'action': 'auto',
              'check': {'tool': 'space_search', 'args': {'date': '2026-12-04', 'from': '14:00', 'to': '18:00', 'kind': '研讨'}},
              'scope': _scopeArgs,
              'until': '2026-12-04 12:00',
            },
          ),
        ]),
      ],
      [const TextDelta('周五下午明德楼研讨室均已约满。有空位时将按以下条件自动预约，预约后通知你。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), spaces: spaces, store: store, model: model);
    await tester.enterText(find.byType(TextField), '周五下午明德楼研讨室要是有空出来的，就帮我约两小时，还是上次那两个同学');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await _settle(tester);

    expect(find.text('已创建自动任务'), findsOneWidget);
    expect(find.text('明德楼研讨室空位预约'), findsOneWidget);
    for (final label in ['检查时间', '执行', '授权', '结束']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('后台刷新时'), findsOneWidget);
    expect(find.text('自动预约 1 次'), findsOneWidget);
    expect(find.text('修改'), findsOneWidget);
    expect(find.text('删除任务'), findsOneWidget);
    expect((await store.all()).single.baseline, isEmpty);

    // 「修改」：在对话里说一句，由助手重建。输入框写好开头，交给用户接着说。
    await tester.tap(find.text('修改'));
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '修改任务「明德楼研讨室空位预约」：');
    expect(field.controller!.selection.baseOffset, field.controller!.text.length);
    expect(tester.takeException(), isNull);
  });

  testWidgets('任务对话（原型第 3 屏）：后台约下的一段带撤销；撤销后任务继续', (tester) async {
    final spaces = _Spaces()..mingde = [_room(_mingde, '305', freeFrom: const Duration(hours: 14), freeTo: const Duration(hours: 16))];
    final store = MemoryTaskStore();
    await store.put(_task());
    final notices = (await tester.runAsync(() => _run(store, spaces, _now)))!;
    expect(notices.single.undoable, true);
    expect(spaces.booked, ['305 14-16']);

    await _show(tester, AssistantPage(nav: _nav, task: _task().id), spaces: spaces, store: store);
    expect(find.text('明德楼研讨室空位预约'), findsWidgets);
    expect(find.text('发现空位，已预约'), findsOneWidget);
    expect(find.textContaining('已预约明德楼 · 305'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await _settle(tester, 5);
    expect(spaces.cancelled, ['n1']);
    final task = (await store.get(_task().id))!;
    expect(task.usesLeft, 1);
    expect(task.state, TaskState.active);
    expect(tester.takeException(), isNull);
  });

  testWidgets('超出授权（原型第 4 屏）：别的楼的空位做成待确认卡，过程行写原因；勾「始终允许」再预约，记一条全局规则', (tester) async {
    final spaces = _Spaces()..library = [_room(_library, '研讨间 B', freeFrom: const Duration(hours: 14), freeTo: const Duration(hours: 17))];
    final store = MemoryTaskStore();
    await store.put(_task());
    await tester.runAsync(() => _run(store, spaces, DateTime(2026, 12, 2, 12, 40)));
    expect(spaces.booked, isEmpty);

    final auth = FixedAuthSettings();
    await _show(tester, AssistantPage(nav: _nav, task: _task().id), spaces: spaces, store: store, auth: auth);
    expect(find.text('有空位，但超出任务授权'), findsOneWidget);
    expect(find.text('超出授权'), findsOneWidget);
    expect(find.text('任务限定明德楼，该空间位于新图书馆'), findsOneWidget);
    await tester.tap(find.text('始终允许预约新图书馆研讨间'));
    await _settle(tester, 3);
    // 卡片顶上一行是办理的种类，按钮是最后一个「预约」。
    await tester.tap(find.text('预约').last);
    await _settle(tester, 5);
    expect(spaces.booked, ['研讨间 B 14-16']);
    expect((await tester.runAsync(() => store.get(_task().id)))!.pending, 0);
    // 规则是全局的，出现在授权页；任务自己的范围不变。
    final rules = (await auth.future).rules;
    expect(rules.single.scope.place, '新图书馆');
    expect((await tester.runAsync(() => store.get(_task().id)))!.scope, isA<BookScope>().having((s) => s.places, 'places', ['明德楼']));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动任务页：只放 Remi 建的任务与调用上限；没有提醒、没有「上课期间不通知」', (tester) async {
    final spaces = _Spaces();
    final store = MemoryTaskStore();
    await store.put(_task().copyWith(pending: 1));
    await _show(tester, const TasksPage(), spaces: spaces, store: store);
    expect(find.text('自动任务'), findsWidgets);
    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('明德楼研讨室空位预约'), findsOneWidget);
    expect(find.text('1 项待确认'), findsOneWidget);
    expect(find.text('上课提醒'), findsNothing);
    expect(find.text('系统'), findsNothing);
    expect(find.text('上课期间不通知'), findsNothing);
    expect(find.text('每日后台模型调用上限'), findsOneWidget);
    expect(find.text('20 次'), findsOneWidget);
    expect(find.text('暂无自动任务'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动任务页：没有任务时写一句怎么建', (tester) async {
    await _show(tester, const TasksPage(), spaces: _Spaces(), store: MemoryTaskStore());
    expect(find.text('暂无自动任务'), findsOneWidget);
    expect(find.textContaining('任务会显示在这里'), findsOneWidget);
    expect(find.text('每日后台模型调用上限'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
