// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/action_services_test.dart
//
// 办理类操作过插件：示例应用「预约冲突提醒」（miniapps/examples/bookguard）包住预约，从预约页、
// Remi、别的迷你应用发起的都经过它。PLUGIN_SHOTS=目录 出截图。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/capabilities/capability.dart' as cap;
import 'package:rucgo/capabilities/general/schema.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/action_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/plugin_types.dart' show resolveShape;
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/assistant_data_provider.dart';
import 'package:rucgo/state/campus_actions.dart';
import 'package:rucgo/state/capabilities.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/reserve/reserve_repository.dart';
import 'package:rucgo/ui/hall/reserve_pages.dart';

import '../agent/fake_data.dart';
import '../miniapp/example_apps.dart';

final _shots = Platform.environment['PLUGIN_SHOTS'];
final _now = DateTime.now();
final _today = DateTime(_now.year, _now.month, _now.day);

/// 一间研讨室，今天 08:00–09:00、09:00–10:00 能约。
class _Reserve implements ReserveRepository {
  final booked = <String>[];
  ReserveBooked result = const ReservePendingApplication();

  Map<String, dynamic> _d(String name) =>
      reserveObject(asJsonObject(File('test/fixtures/$name.json').readAsStringSync()));

  @override
  Future<ReserveResourceDetail> resource(int id) async => ReserveResourceDetail.fromJson(_d('reserve_resource_285'));

  @override
  Future<Map<DateTime, List<ReserveSlot>>> availability({
    required int resourceId,
    required DateTime from,
    required DateTime to,
  }) async {
    final day = from.toIso8601String().substring(0, 10);
    final cells = (_d('reserve_slots_285')['592'] as List).cast<Map<String, dynamic>>();
    return {
      from: [for (final c in cells) ReserveSlot.fromJson({...c, 'date': day})],
    };
  }

  @override
  Future<ReserveBooked> book(int resourceId, List<ReserveSlot> slots) async {
    booked.add([for (final s in slots) s.label].join(','));
    return result;
  }

  @override
  Future<List<ReserveOrder>> orders({int page = 1, int pageSize = 20}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

/// 起名叫别的应用：从它的界面发起预约。
class _OtherApp implements cap.CapabilityCaller {
  @override
  String get id => 'app:other';
  @override
  String get name => '别的应用';
  @override
  Set<String> get scopes => const {'spaces:book', 'spaces:read'};
  @override
  Future<bool> confirm(cap.Capability capability, String summary) async => true;
}

/// Remi 的一个写工具：约下给定的几格。
class _BookTool extends WriteTool {
  _BookTool(this.slots);

  final List<ReserveSlot> slots;

  @override
  String get name => 'book';
  @override
  Consequence get consequence => Consequence.reversible;
  @override
  String get description => '预约';
  @override
  Map<String, Object?> get parameters => const {'type': 'object', 'properties': <String, Object?>{}};
  @override
  Set<String> get sites => const {};
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const GradesTopic();

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    Future<ToolOutput> book() async {
      await context.data.bookCommunity(285, slots);
      return const ToolOutput(data: {'done': true});
    }

    return WriteStep(
      intent: '预约研讨室',
      execute: book,
      card: (pending) => ToolOutput(
        data: const <String, Object?>{'pending': true},
        cards: [
          PendingActionCard(PendingAction(
            kind: ActionKind.activityJoin,
            title: '研讨室',
            lines: const [],
            confirm: pending,
            describe: '预约研讨室',
            run: book,
          )),
        ],
      ),
    );
  }
}

void main() {
  late Directory dir;
  late _Reserve reserve;
  late ProviderContainer container;

  setUp(allowExamples);
  setUp(() {
    rootBundle.clear();
    dir = Directory.systemTemp.createTempSync('bookguard');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    reserve = _Reserve();
  });

  tearDown(() {
    UserApps.installed = const [];
    MiniAppHosts.stopAll();
    dir.deleteSync(recursive: true);
  });

  /// 等应用那边（另一个 isolate）跑出结果，再走完转场。
  Future<void> run(WidgetTester tester, bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ok(), isTrue, reason: '等了 4 秒还没变');
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  bool see(String text) => find.textContaining(text).evaluate().isNotEmpty;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    container = ProviderContainer(retry: (_, _) => null, overrides: [
      reserveRepositoryProvider.overrideWithValue(reserve),
      scheduleRangeProvider.overrideWith((ref, range) async => [
        ScheduleDay(day: range.from, events: [
          ScheduleEvent(
            title: '并行计算', location: '教一1302', note: '', category: '课表', categoryId: ScheduleEvent.courseCategory,
            from: DateTime(range.from.year, range.from.month, range.from.day, 8, 30),
            to: DateTime(range.from.year, range.from.month, range.from.day, 9),
          ),
        ]),
      ]),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        navigatorKey: container.read(rootNavigatorProvider),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        builder: (context, child) => RepaintBoundary(
          key: const ValueKey('shot'),
          child: PluginHost(kernel: container.read(pluginKernelProvider), child: child!),
        ),
        home: const ReserveResourcePage(resourceId: 285, title: '研讨室'),
      ),
    ));
    await tester.runAsync(() => pluginsSettled(container.read(pluginKernelProvider)));
    await run(tester, () => see('我已阅读'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我已阅读'));
    await tester.pumpAndSettle();
  }

  Future<List<ReserveSlot>> slots() async =>
      [...(await reserve.availability(resourceId: 285, from: _today, to: _today))[_today]!.where((s) => s.bookable)];

  testWidgets('预约页、Remi、别的应用发起的预约都经过它；不办、照样办、不冲突、停用', (tester) async {
    if (_shots != null) await _fonts();
    UserApps.installed = const [bookGuardApp];
    await open(tester);

    // 一、预约页。
    Future<void> bookFromPage(String slot, bool Function() until) async {
      await tester.tap(find.text(slot));
      await tester.pump();
      await tester.tap(find.text('预约 1 个时段'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('预约').last);
      await run(tester, until);
    }

    await bookFromPage('08:00–09:00', () => see('时间冲突'));
    expect(see('08:00-09:00 与「并行计算」时间冲突'), isTrue);
    expect(see('预约冲突提醒'), isTrue);
    await _shot(tester, 'action-stopped');
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(reserve.booked, isEmpty);
    expect(see('预约失败'), isFalse, reason: '用户自己决定不办，不再报失败');

    // 没有选中的一格还在，再点一次就照样办。
    await tester.tap(find.text('预约 1 个时段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预约').last);
    await run(tester, () => see('时间冲突'));
    await tester.tap(find.text('继续办理'));
    await run(tester, () => reserve.booked.isNotEmpty);
    expect(reserve.booked, ['08:00-09:00'], reason: '只交一次');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    reserve.booked.clear();

    // 二、Remi：不弹框，做成待确认卡片并把原因告诉模型；用户按了才问。
    final free = (await tester.runAsync(slots))!;
    final box = ToolBox(
      [_BookTool(free.take(1).toList())],
      context: ToolContext(
        data: container.read(assistantDataProvider)('中关村校区'),
        refs: RefTable(),
        now: testNow,
      ),
      authorization: testAuthSession(MemoryAuthStore(const AuthSettings(mode: AuthMode.all))),
    );
    ToolRun? result;
    box.run(const ToolCall(id: '1', name: 'book', arguments: '{}')).then((r) => result = r).ignore();
    await run(tester, () => result != null);
    expect(result!.content, contains('与「并行计算」时间冲突'));
    expect(result!.content, contains('待确认卡片'));
    expect(see('继续办理'), isFalse);
    expect(reserve.booked, isEmpty);
    final card = (result!.output!.cards.single as PendingActionCard).action;
    card.run().ignore();
    await run(tester, () => see('继续办理'));
    await tester.tap(find.text('继续办理'));
    await run(tester, () => card.state == PendingActionState.done);
    expect(reserve.booked, ['08:00-09:00']);
    reserve.booked.clear();

    // 三、别的应用。
    final registry = container.read(capabilityRegistryProvider);
    Object? answer;
    void bookFromApp(int slot) {
      answer = null;
      registry
          .call('spaces.book@1', {'room': 285, 'date': _today.toIso8601String().substring(0, 10), 'times': [free[slot].timeId]}, _OtherApp())
          .then((v) => answer = v, onError: (Object e) => answer = e);
    }

    bookFromApp(0);
    await run(tester, () => see('继续办理'));
    await tester.tap(find.text('取消').last);
    await run(tester, () => answer != null);
    expect(answer, isA<cap.CapabilityError>().having((e) => e.code, 'code', cap.CapabilityError.declined));
    expect(reserve.booked, isEmpty);

    // 不冲突的不打扰；约成了，应用记下一笔。
    reserve.result = const ReserveDone();
    bookFromApp(1);
    await run(tester, () => answer != null);
    expect(answer, {'next': 'done'});
    expect(reserve.booked, ['09:00-10:00']);
    reserve.booked.clear();

    String saved() => [
      for (final f in dir.listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.json')) f.readAsStringSync(),
    ].join();
    await run(tester, () => saved().contains('09:00-10:00'));
    expect(saved(), isNot(contains('08:00-09:00')), reason: '没约成的不记');

    // 停用：冲突也不再拦。
    UserApps.installed = const [];
    UserApps.changes.value++;
    await run(tester, () => !container.read(pluginKernelProvider).isActive(bookGuardApp.caller));
    bookFromApp(0);
    await run(tester, () => answer != null);
    expect(reserve.booked, ['08:00-09:00']);
  });

  group('不同的拦法', () {
    final slot = ReserveSlot(
      timeId: 1, date: _today, label: '08:00-09:00', from: const Duration(hours: 8), to: const Duration(hours: 9),
      status: 1, margin: 1, total: 1, opensOn: null,
    );

    ProviderContainer container(Future<bool?> Function(ActionStopped) prompt) {
      final c = ProviderContainer(retry: (_, _) => null, overrides: [
        reserveRepositoryProvider.overrideWithValue(reserve),
        actionPromptProvider.overrideWithValue(prompt),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test('说了不能继续的：不问用户，直接带原因停下', () async {
      final c = container((_) => fail('不该问'));
      await c.read(pluginKernelProvider).install(_Guard((r, next) => throw const Blocked('今天不约', by: 'guard')));
      await expectLater(
        c.read(campusActionsProvider).bookCommunity(285, [slot]),
        throwsA(isA<ActionStopped>().having((e) => e.reason, 'reason', '今天不约')),
      );
      expect(reserve.booked, isEmpty);
    });

    test('没有界面可问：停下，不放行', () async {
      final c = container((_) async => null);
      await c.read(pluginKernelProvider).install(
        _Guard((r, next) => throw const Blocked('冲突', by: 'guard', canContinue: true)),
      );
      await expectLater(c.read(campusActionsProvider).bookCommunity(285, [slot]), throwsA(isA<ActionStopped>()));
      expect(reserve.booked, isEmpty);
    });

    test('用户装的插件改不了内容；它自己出错也不多办一次、不少办一次', () async {
      final c = container((_) => fail('不该问'));
      final other = ReserveSlot(
        timeId: 2, date: _today, label: '20:00-21:00', from: const Duration(hours: 20), to: const Duration(hours: 21),
        status: 1, margin: 1, total: 1, opensOn: null,
      );
      await c.read(pluginKernelProvider).install(_Guard((r, next) async {
        await next(ActionRequest(CommunityRequest(1, [other], name: ''), r.school));
        throw StateError('坏了');
      }));
      await c.read(campusActionsProvider).bookCommunity(285, [slot]);
      expect(reserve.booked, ['08:00-09:00']);
    });
  });

  test('交给应用的样子合写好的形状', () {
    final shapes = {for (final a in openActions) a.name: a};
    final slot = ReserveSlot(
      timeId: 1, date: _today, label: '08:00-09:00', from: const Duration(hours: 8), to: const Duration(hours: 9),
      status: 1, margin: 1, total: 1, opensOn: null,
    );
    void check(String name, Object? args, Object? result) {
      final type = shapes[name]!;
      expect(shapeError(resolveShape(type.args), args, name), isNull);
      // 没有结果的操作，形状也写成空。
      type.result == null ? expect(result, isNull) : expect(shapeError(resolveShape(type.result), result, name), isNull);
    }

    check(
      spaceBook.name,
      spaceBookJs.args(CommunityRequest(285, [slot], name: '研讨室')),
      spaceBookJs.encodeResult(const ReserveNeedsApplication(1)),
    );
    check(activityJoin.name, activityJoinJs.args((id: 5, detail: null)), activityJoinJs.encodeResult('报名成功'));
    check(activityLeave.name, activityLeaveJs.args(5), activityLeaveJs.encodeResult('已取消'));
    check(hallRevoke.name, hallRevokeJs.args(1), hallRevokeJs.encodeResult(null));
  });

  test('改学校系统的都经过 CampusActions', () {
    // 仓库里会改学校的方法；别处调它就绕过了插件。
    final writes = RegExp(
      r'(?:Repository(?:Provider\)*)?|[rR]epo|booking|evaluationSourceProvider\([^)]*\)\)?)\s*\.'
      r'(book|cancel|register|submit|revoke|reportLoss|cancelLoss|saveEvaluation|submitEvaluations)\(',
    );
    final missed = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && f.path != 'lib/state/campus_actions.dart')
          for (final m in writes.allMatches(f.readAsStringSync()))
            // 卡片背后的对象也叫 booking，它们再经 AssistantData 走到 CampusActions。
            if (!(f.path.startsWith('lib/ui/assistant/') && m[0]!.startsWith('booking'))) '${f.path}：${m[0]}',
    ];
    expect(missed, isEmpty);
  });
}

class _Guard extends Plugin {
  _Guard(this.fn);

  final Interceptor<ActionRequest<SpaceRequest, ReserveBooked>, ReserveBooked> fn;

  @override
  String get id => 'guard';
  @override
  Trust get trust => Trust.user;
  @override
  Grants get grants => Grants(intercept: {spaceBook.name});
  @override
  void setup(PluginScope scope) => scope.intercept(spaceBook, fn);
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Future<void> _fonts() async {
  final f = File('/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  if (!f.existsSync()) return;
  await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
}
