import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/background/refresh.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/background/due_jobs.dart' show dueScheduleProvider;
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/activities.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/graduate.dart';
import 'package:rucgo/state/grade_watch.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/ui/today/today_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agenda/school_todos_test.dart' show Finance, record;
import 'support/reminders.dart' show FakeNotifications;

/// 只记在内存里的设置存储。
class _Prefs implements SharedPreferencesWithCache {
  final values = <String, Object>{};

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  bool? getBool(String key) => values[key] as bool?;

  @override
  int? getInt(String key) => values[key] as int?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('今天页不该用到 ${invocation.memberName}');
}

/// 数每个 provider 的取数跑了几次：建出来算一次；之后不是从加载中出来的变化（变回
/// 加载中、直接换成新的失败）也算一次。
///
/// 仓库都没注入，真去取的一律失败（多半当场失败，连加载中都没有）；数的是「去取了
/// 没有」，不是取没取到。
final class _Loads extends ProviderObserver {
  final counts = <String, int>{};

  String _name(ProviderObserverContext c) =>
      '${c.provider.name ?? c.provider.runtimeType}${c.provider.argument == null ? '' : '(${c.provider.argument})'}';

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) {
    if (value is AsyncValue) counts.update(_name(context), (n) => n + 1, ifAbsent: () => 1);
  }

  @override
  void didUpdateProvider(ProviderObserverContext context, Object? previousValue, Object? newValue) {
    if (newValue is AsyncValue && !(previousValue is AsyncValue && previousValue.isLoading)) {
      counts.update(_name(context), (n) => n + 1, ifAbsent: () => 1);
    }
  }

  /// 拿走这一段的计数，从零再数。
  Map<String, int> take() {
    final taken = Map.of(counts);
    counts.clear();
    return taken;
  }
}

String _describe(Map<String, int> loads) =>
    (loads.entries.map((e) => e.value == 1 ? e.key : '${e.key} ×${e.value}').toList()..sort()).join('\n  ');

CardAccount get _account => CardAccount(
      balance: 8630,
      statusLabel: '正常',
      validUntil: DateTime(2030),
      lastTradeAt: null,
      serial: 'x',
      holder: 'x',
      kind: 'x',
    );

TermCalendar _term() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1) - 11 * 7);
  final breakStart = monday.add(const Duration(days: 18 * 7));
  return TermCalendar(termStart: monday, breakStart: breakStart, milestones: [
    Milestone(kind: MilestoneKind.termStart, name: '学期开始', start: monday, end: monday),
    Milestone(kind: MilestoneKind.vacation, name: '寒假', start: breakStart, end: breakStart),
  ]);
}

void main() {
  testWidgets('默认布局：冷启动只取看得见的；切走再切回只补过期的', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final loads = _Loads();
    final prefs = _Prefs();
    final visible = ValueNotifier(true);
    // 钟拨到今天下午两点：饭点（建议里推食堂）会去取五分钟就过期的食堂热度，切走 5 分钟
    // 回来理应重取，「一个也不重取」就随跑测试的钟点时对时错。两点、两点零五、四点零五
    // 都不在饭点。日期仍用今天，学期、本月流水这些按真实日期算的才对得上。
    final today = DateTime.now();
    var now = DateTime(today.year, today.month, today.day, 14);
    // 各数据源照常走新鲜度，取数本身换成立刻给一份空的。
    Future<T> fake<T>(Ref ref, Source source, T value) => ref.source(source, () async => value);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      observers: [loads],
      overrides: [
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
        ),
        dueScheduleProvider.overrideWithValue((_, _) async {}),
        sourceClockProvider.overrideWithValue(() => now),
        scheduleOutlookProvider.overrideWith(
            (ref) => fake(ref, Sources.schedule, const ScheduleOutlook(allDay: [], remaining: []))),
        termCalendarProvider.overrideWith((ref) => fake(ref, Sources.termCalendar, _term())),
        noticePreviewProvider.overrideWith((ref) => fake(ref, Sources.notices, const NoticePage(items: [], total: 0))),
        cardAccountProvider.overrideWith((ref) => fake(ref, Sources.cardAccount, _account)),
        monthlyBillProvider.overrideWith((ref, key) => ref.source(Sources.monthlyBill, () async => const MonthlyBill(total: 0, items: []), argument: key)),
        monthTradesProvider.overrideWith((ref, key) => ref.source(Sources.monthTrades, () async => const <Trade>[], argument: key)),
        dormPowerProvider.overrideWith((ref) => fake(ref, Sources.dormPower, const DormPower(null, null))),
        myReservationsProvider.overrideWith((ref) => fake(ref, Sources.reservations, const <Reservation>[])),
        evaluationBatchesProvider.overrideWith((ref) => fake(ref, Sources.evaluationBatches, const <EvaluationBatch>[])),
        undergradTranscriptProvider.overrideWith((ref) => fake(ref, Sources.undergradTranscript, const UndergradTranscript([]))),
        hallApplicationsProvider.overrideWith((ref) => fake(ref, Sources.hallApplications, const <HallApplication>[])),
        scoreBreakdownProvider.overrideWith((ref) => fake(ref, Sources.scoreBreakdown, const ScoreBreakdown([]))),
        upcomingActivitiesProvider.overrideWith((ref) => fake(ref, Sources.upcomingActivities, const <ActivitySummary>[])),
        financeRepositoryProvider.overrideWithValue(Finance(fresh: record(const []))),
        // 身份本来就存在本机，不算一次取数。
        accountProvider.overrideWith((ref) async => const Account(identities: [
              Identity(
                  code: '2023000000', name: '某某', category: '学生', alumni: false,
                  orgCode: '101700', orgName: '信息学院', levelText: '本科'),
            ], currentCode: '2023000000')),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: visible,
            builder: (context, on, child) => TickerMode(enabled: on, child: child!),
            child: TodayPage(nav: TodayNav(openCard: () {}, openTimetable: () {})),
          ),
        ),
      ),
    ));
    // 外壳在第一帧之后跑的那一遍。
    warmUp(ProviderScope.containerOf(tester.element(find.byType(TodayPage))));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final cold = loads.take();
    // 冷启动那一遍取到申请时记下「看过的」起点：此刻只看不写，没有起点就看不出变化。
    expect(prefs.values, contains(PrefsWatchStore.key('hall', hallSeenCursor)));

    Future<Map<String, int>> away(Duration gone) async {
      visible.value = false;
      await tester.pump();
      await tester.pump(gone);
      now = now.add(gone);
      visible.value = true;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return loads.take();
    }

    final fiveMinutes = await away(const Duration(minutes: 5));
    final twoHours = await away(const Duration(hours: 2));

    debugPrint('冷启动：\n  ${_describe(cold)}');
    debugPrint('切走 5 分钟再切回：\n  ${_describe(fiveMinutes)}');
    debugPrint('切走 2 小时再切回：\n  ${_describe(twoHours)}');

    // 页面与冷启动那一遍各要各的，同一个源只取一次；考试、报修、研究生成绩不在这一遍里。
    expect(cold.keys, containsAll(['scheduleOutlook', 'cardAccount', 'noticePreview', 'myReservations', 'hallApplications']));
    expect(cold.values, everyElement(1));
    expect(cold.keys, isNot(anyOf(contains('exams'), contains('repairTickets'), contains('grades'))));
    // 都没过期：一个也不重取。
    expect(fiveMinutes, isEmpty);
    // 过了一小时、一刻钟的那几样过期了，回来时各补一次；六小时、一天的不动。
    expect(twoHours.keys, containsAll(['scheduleOutlook', 'cardAccount', 'dormPower', 'noticePreview', 'myReservations']));
    expect(twoHours.keys, isNot(contains('termCalendar')));
    expect(twoHours.keys, isNot(contains('undergradTranscript')));
    expect(twoHours.values, everyElement(1));
  });
}
