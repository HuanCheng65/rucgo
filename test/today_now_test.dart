import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/grade_watch.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/hospital.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/library.dart';
import 'package:rucgo/state/visitor.dart';
import 'package:rucgo/systems/library/library.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/hospital/hospital.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/visitor/visitor.dart';
import 'package:rucgo/systems/watch.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_settings.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/ui/today/today_glance.dart';
import 'package:rucgo/ui/today/today_now.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Prefs implements SharedPreferencesWithCache {
  _Prefs(this.values);

  final Map<String, Object> values;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  bool? getBool(String key) => values[key] as bool?;

  /// 长按「不再显示」写设置。
  @override
  Future<void> setStringList(String key, List<String> value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('此刻不该用到 ${invocation.memberName}');
}

/// 今天是第 12 周：开学在 11 周前那个周一。
TermCalendar _term() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1) - 11 * 7);
  final breakStart = monday.add(const Duration(days: 18 * 7));
  return TermCalendar(termStart: monday, breakStart: breakStart, milestones: [
    Milestone(kind: MilestoneKind.termStart, name: '学期开始', start: monday, end: monday),
    Milestone(kind: MilestoneKind.vacation, name: '寒假', start: breakStart, end: breakStart),
  ]);
}

/// 测试里的此刻：一个周三的中午，离半夜远，「今天」「明天」不会跨过去。
final _noon = DateTime(2026, 12, 2, 12);

/// 开着的评教批次，离截止还有 [daysLeft] 天，两门没提交。
EvaluationReminder _evaluation(int daysLeft) {
  final now = _noon;
  String stamp(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} 00:00:00';
  final batch = jwBatch({
    'id': 'b',
    'pjpc_name': '期末评教',
    'kssj': stamp(now.subtract(const Duration(days: 14))),
    'jssj': stamp(DateTime(now.year, now.month, now.day + daysLeft)),
    'pjdffscode': '1',
  });
  EvaluationCourse course(String name) =>
      jwCourse({'ids': name, 'kc_name': name, 'sfsavecode': '0', 'sfsubmitcode': '0'});
  return EvaluationReminder(
      round: EvaluationRound(batch: batch, forbidden: false, courses: [course('并行计算'), course('数据库')]));
}

CardAccount _account(int balance) => CardAccount(
      balance: balance,
      statusLabel: '正常',
      validUntil: DateTime(2030),
      lastTradeAt: null,
      serial: 'x',
      holder: 'x',
      kind: 'x',
    );

/// 今天 [from] 开始的一节课，上 95 分钟。
ScheduleOutlook _classAt(DateTime from) {
  final today = DateTime(from.year, from.month, from.day);
  final lesson = ScheduleEvent(
    title: '网络与通信01',
    location: '立德807',
    note: '',
    category: '课表',
    categoryId: -2,
    from: from,
    to: from.add(const Duration(minutes: 95)),
  );
  return ScheduleOutlook(allDay: const [], remaining: [lesson], days: [
    ScheduleDay(day: today, events: [lesson]),
  ]);
}

Reservation _reservationAt(DateTime start) => Reservation(
      site: librarySite,
      id: 'r1',
      roomName: '图书馆研讨室 A302',
      date: DateTime(start.year, start.month, start.day),
      from: Duration(hours: start.hour, minutes: start.minute),
      to: Duration(hours: start.hour + 2, minutes: start.minute),
      status: 0,
      statusText: '',
      signText: '',
    );

/// 页面上放了 [members]。[inHand] 里的源已经有人取到手上（冷启动那一遍、别的页面），
/// 之后没人再看它们。
Future<void> _show(
  WidgetTester tester, {
  List<String> members = const ['grades'],
  int balance = 8630,
  EvaluationReminder? evaluation,
  ScheduleOutlook? schedule,
  List<Reservation> reservations = const [],
  List<Exam> exams = const [],
  List<HallApplication> applications = const [],
  List<VisitorBooking> visitors = const [],
  List<RepairTicket> repairs = const [],
  List<LibraryLoan> loans = const [],
  List<HospitalBooking> hospital = const [],
  Map<String, Object> prefs = const {},
  Set<String> inHand = const {'cardAccount'},
  DateTime Function()? clock,
  List<List<NowItem>>? shown,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final layout = jsonEncode([
    for (final (i, id) in members.indexed)
      TileSlot(key: id, members: [id], rect: GridRect(id, i, 0, 1, 1)).toJson(),
  ]);
  final warm = ValueNotifier(true);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(_Prefs({todayTilesKey: layout, ...prefs})),
      sourceClockProvider.overrideWithValue(clock ?? () => _noon),
      termCalendarProvider.overrideWith((ref) async => _term()),
      cardAccountProvider.overrideWith((ref) => ref.source(Sources.cardAccount, () async => _account(balance))),
      scheduleOutlookProvider.overrideWith(
          (ref) => ref.source(Sources.schedule, () async => schedule ?? _classAt(DateTime(2000)))),
      scheduleCoursesProvider.overrideWith((ref) async => const {}),
      myReservationsProvider.overrideWith((ref) => ref.source(Sources.reservations, () async => reservations)),
      hallApplicationsProvider.overrideWith((ref) => ref.source(Sources.hallApplications, () async => applications)),
      visitorBookingsProvider.overrideWith((ref) => ref.source(Sources.visitorBookings, () async => visitors)),
      hospitalBookingsProvider.overrideWith((ref) => ref.source(Sources.hospitalBookings, () async => hospital)),
      repairTicketsProvider.overrideWith((ref) => ref.source(Sources.repairTickets, () async => repairs)),
      libraryLoansProvider.overrideWith((ref) =>
          ref.source(Sources.libraryLoans, () async => LibraryLoans(loans: loans, remaining: null))),
      examsProvider.overrideWith((ref) => ref.source(Sources.exams,
          () async => [(const ExamBatch(id: 'q', term: '2026-2027-1', name: '期末考试', note: null), exams)])),
      // 别处取到一半的电量：还没有值，此刻不提它。
      dormPowerProvider.overrideWith((ref) => Completer<DormPower>().future),
      evaluationReminderProvider.overrideWith((ref) async => evaluation),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: Column(children: [
          const TodayGlance(),
          TodayNow(
            nav: TodayNav(openCard: () {}, openTimetable: () {}),
            onShown: (items) => shown?.add(items),
          ),
          ValueListenableBuilder(
            valueListenable: warm,
            builder: (context, on, _) => on
                ? Consumer(builder: (context, ref, _) {
                    if (inHand.contains('cardAccount')) ref.watch(cardAccountProvider);
                    if (inHand.contains('scheduleOutlook')) ref.watch(scheduleOutlookProvider);
                    if (inHand.contains('myReservations')) ref.watch(myReservationsProvider);
                    if (inHand.contains('exams')) ref.watch(examsProvider);
                    if (inHand.contains('hallApplications')) ref.watch(hallApplicationsProvider);
                    return const SizedBox.shrink();
                  })
                : const SizedBox.shrink(),
          ),
        ]),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  warm.value = false;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// 卡上那段字此刻用的主题：紧急的整张反色。
RucColors _colorsAt(WidgetTester tester, String text) =>
    Theme.of(tester.element(find.text(text))).extension<RucColors>()!;

void main() {
  testWidgets('日期下那一行只写星期与第几周；没事时此刻不出现', (tester) async {
    await _show(tester);

    final weekday = DateFormat.EEEE('zh').format(DateTime.now());
    expect(find.text('$weekday · 第 12 周'), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('没放余额、余额又不够一顿饭：手上有这份数据时，此刻出一张反色的卡', (tester) async {
    await _show(tester, balance: 430);

    expect(find.text('余额 · 不足'), findsOneWidget);
    expect(find.text('¥4.30'), findsOneWidget);
    expect(_colorsAt(tester, '¥4.30').surface, RucColors.light.textPrimary);
    // 只有一件：铺满内容宽。
    final card = tester.getSize(find.ancestor(of: find.text('¥4.30'), matching: find.byType(SizedBox)).first);
    expect(card.width, 390 - 40);
  });

  testWidgets('放了余额磁贴：磁贴自己说，此刻不重复', (tester) async {
    await _show(tester, balance: 430, members: ['balance']);

    expect(find.text('余额 · 不足'), findsNothing);
  });

  testWidgets('没放余额、也没人取过：此刻不为它去取', (tester) async {
    await _show(tester, balance: 430, inHand: const {});

    expect(find.text('余额 · 不足'), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(TodayNow)));
    expect(container.read(cardAccountProvider.exists), isFalse);
  });

  testWidgets('余额三小时前取到的还算数，再早就不说了', (tester) async {
    var now = _noon;
    await _show(tester, balance: 430, clock: () => now);
    expect(find.text('¥4.30'), findsOneWidget);

    now = now.add(const Duration(hours: 3));
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('¥4.30'), findsNothing);
  });

  testWidgets('评教期：放没放评教磁贴都说', (tester) async {
    await _show(tester, members: ['grades', 'evaluation'], evaluation: _evaluation(6));

    expect(find.text('评教 · 还剩 6 天'), findsOneWidget);
    expect(find.text('2 门未提交'), findsOneWidget);
  });

  testWidgets('设置里关掉评教：此刻不说，也不为它去取', (tester) async {
    await _show(tester, evaluation: _evaluation(6), prefs: {
      TodaySettingsKeys.nowHidden: ['evaluation'],
    });

    expect(find.text('2 门未提交'), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(TodayNow)));
    expect(container.read(evaluationReminderProvider.exists), isFalse);
  });

  testWidgets('此刻的总开关关掉：一件都不说', (tester) async {
    await _show(tester, balance: 430, evaluation: _evaluation(1), prefs: {TodaySettingsKeys.nowOn: false});

    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('长按一张卡：「不再显示」这一类，卡收走并提示；另一项进此刻设置', (tester) async {
    await _show(tester, balance: 430, evaluation: _evaluation(6));

    await tester.longPress(find.text('¥4.30'));
    await tester.pumpAndSettle();
    expect(find.text('此刻设置'), findsOneWidget);
    await tester.tap(find.text('不再显示「余额和电量」'));
    await tester.pumpAndSettle();
    expect(find.text('¥4.30'), findsNothing);
    expect(find.text('2 门未提交'), findsOneWidget);
    expect(find.text('此刻不再显示「余额和电量」'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('¥4.30'), findsOneWidget);
    await tester.longPress(find.text('¥4.30'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('不再显示「余额和电量」'));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('2 门未提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('此刻设置'));
    await tester.pumpAndSettle();
    expect(find.text('显示在日期下方，列出即将开始或临近截止的事项。首页已有对应磁贴的，不重复显示。'), findsOneWidget);
    expect(find.text('9 类'), findsOneWidget);
  });

  testWidgets('没放课表：一小时内的下一节出现，十分钟内反色；两件时紧急的在前，每张露出下一张一截',
      (tester) async {
    final soon = _noon.add(const Duration(minutes: 8, seconds: 30));
    await _show(tester,
        schedule: _classAt(soon), inHand: const {'scheduleOutlook'}, evaluation: _evaluation(6));

    expect(find.text('上课 · 8 分钟后'), findsOneWidget);
    expect(find.text('网络与通信01 · 立德807'), findsOneWidget);
    expect(_colorsAt(tester, '网络与通信01 · 立德807').surface, RucColors.light.textPrimary);
    // 紧急的上课排在评教前面。
    expect(tester.getTopLeft(find.text('网络与通信01 · 立德807')).dx,
        lessThan(tester.getTopLeft(find.text('2 门未提交')).dx));
    final card = tester.getSize(
        find.ancestor(of: find.text('网络与通信01 · 立德807'), matching: find.byType(SizedBox)).first);
    expect(card.width, 390 - 40 - TodayNow.peek);
  });

  testWidgets('少一张卡：在原处收窄、淡出，旁边的跟着补过来；减少动态效果时直接没了', (tester) async {
    for (final reduced in [false, true]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      var now = _noon;
      await tester.pumpWidget(const SizedBox());
      await _show(tester,
          reservations: [_reservationAt(now.add(const Duration(minutes: 25)))],
          evaluation: _evaluation(6),
          inHand: const {'myReservations'},
          clock: () => now);
      final left = tester.getTopLeft(find.text('2 门未提交')).dx;
      expect(find.text('图书馆研讨室 A302'), findsOneWidget);

      now = now.add(const Duration(minutes: 15));
      await tester.pump(const Duration(minutes: 1));
      await tester.pump(const Duration(milliseconds: 40));
      if (reduced) {
        expect(find.text('图书馆研讨室 A302'), findsNothing);
      } else {
        expect(find.text('图书馆研讨室 A302'), findsOneWidget);
        final moving = tester.getTopLeft(find.text('2 门未提交')).dx;
        expect(moving, lessThan(left));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('图书馆研讨室 A302'), findsNothing);
        expect(tester.getTopLeft(find.text('2 门未提交')).dx, lessThan(moving));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('下一节还在一小时以后：不说', (tester) async {
    await _show(tester,
        schedule: _classAt(_noon.add(const Duration(hours: 2))), inHand: const {'scheduleOutlook'});

    expect(find.textContaining('上课'), findsNothing);
  });

  testWidgets('放了课表磁贴：下一节由磁贴说', (tester) async {
    await _show(tester,
        members: ['schedule'],
        schedule: _classAt(_noon.add(const Duration(minutes: 8))),
        inHand: const {'scheduleOutlook'});

    expect(find.text('上课 · 8 分钟后'), findsNothing);
  });

  testWidgets('今天的预约：半小时内反色；预约过了 15 分钟没再取，不再当事实说', (tester) async {
    var now = _noon;
    final start = now.add(const Duration(minutes: 25));
    await _show(tester,
        reservations: [_reservationAt(start)], inHand: const {'myReservations'}, clock: () => now);

    expect(find.text('预约 · 25 分钟后'), findsOneWidget);
    expect(_colorsAt(tester, '图书馆研讨室 A302').surface, RucColors.light.textPrimary);

    now = now.add(const Duration(minutes: 15));
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('图书馆研讨室 A302'), findsNothing);
  });

  testWidgets('没放考试磁贴：明天的考试写明天几点，后天的不说', (tester) async {
    final now = _noon;
    String day(int offset) {
      final d = DateTime(now.year, now.month, now.day + offset);
      return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    }

    Exam exam(String course, int offset) => Exam(
          course: course,
          time: '${day(offset)} 08:00-10:00',
          session: '第一周上午',
          weekday: DateTime(now.year, now.month, now.day + offset).weekday,
          room: '公教二 2104',
          seat: null,
          className: course,
          conflict: false,
        );
    await _show(tester, exams: [exam('数据库系统概论', 1), exam('操作系统', 2)], inHand: const {'exams'});

    expect(find.text('考试 · 明天 08:00'), findsOneWidget);
    expect(find.text('数据库系统概论 · 公教二 2104'), findsOneWidget);
    expect(find.textContaining('操作系统'), findsNothing);
  });

  testWidgets('今天的考试一小时内开始：写几分钟后，反色', (tester) async {
    final exam = Exam(
      course: '数据库系统概论',
      time: '2026-12-02 12:40-14:40',
      session: '第一周下午',
      weekday: 3,
      room: null,
      seat: null,
      className: null,
      conflict: false,
    );
    await _show(tester, exams: [exam], inHand: const {'exams'});

    expect(find.text('考试 · 40 分钟后'), findsOneWidget);
    expect(_colorsAt(tester, '数据库系统概论').surface, RucColors.light.textPrimary);
  });

  testWidgets('没放「我的申请」：上次看过以来有了结果的申请出一张卡', (tester) async {
    HallApplication application(int status, String text) => HallApplication(
          instId: 1,
          appId: 1,
          name: '研究生请假',
          status: status,
          statusText: text,
          node: null,
          created: DateTime(2026, 11, 20),
          finished: null,
          viewPage: Uri.parse('https://example.invalid/1'),
          thirdParty: false,
        );
    await _show(tester,
        applications: [application(2, '已办结')],
        inHand: const {'hallApplications'},
        prefs: {
          PrefsWatchStore.key('hall', hallSeenCursor): jsonEncode(cursorOf([application(0, '审批中')])),
        });

    expect(find.text('申请 · 已办结'), findsOneWidget);
    expect(find.text('研究生请假'), findsOneWidget);
  });

  VisitorBooking visitorOn(int day, {String name = '王思远', String id = 'o1'}) => VisitorBooking(
      orderId: id,
      visitBatch: 'b1',
      name: name,
      phone: '',
      purpose: '参访游玩',
      start: DateTime(2026, 12, day, 14),
      end: DateTime(2026, 12, day, 23, 55),
      status: VisitorStatus.valid,
      campus: '',
      gates: '',
    );
  VisitorBooking visitorToday() => visitorOn(2);

  testWidgets('用过访客预约：今天、明天的访客各出一张卡，第一行带状态；后天的不说', (tester) async {
    await _show(tester,
        visitors: [visitorToday(), visitorOn(3, name: '李明', id: 'o2'), visitorOn(4, name: '赵六', id: 'o3')],
        inHand: const {},
        prefs: {visitorUsedKey: true});
    expect(find.text('访客 · 已生效 · 14:00'), findsOneWidget);
    expect(find.text('王思远'), findsOneWidget);
    expect(find.text('访客 · 已生效 · 明天 14:00'), findsOneWidget);
    expect(find.text('赵六'), findsNothing);
  });

  HospitalBooking hospitalOn(int day, int hour, String department, {bool active = true}) => HospitalBooking(
      department: department,
      kind: '普通门诊',
      start: DateTime(2026, 12, day, hour, 20),
      active: active,
      cardNumber: '',
      serial: '',
      cancelKey: null,
    );

  testWidgets('挂过号：今天还没到的、明天的各一张卡，写几点前取号；过了的、取消的、后天的不说', (tester) async {
    await _show(tester,
        hospital: [
          hospitalOn(2, 9, '内科'),
          hospitalOn(2, 15, '外科'),
          hospitalOn(2, 16, '妇科', active: false),
          hospitalOn(3, 9, '口腔科'),
          hospitalOn(4, 9, '眼科'),
        ],
        inHand: const {},
        prefs: {HospitalKeys.used: true});
    expect(find.text('挂号 · 16:30 前取号'), findsOneWidget);
    expect(find.text('外科 · 15:20'), findsOneWidget);
    expect(find.text('挂号 · 明天 11:00 前取号'), findsOneWidget);
    expect(find.text('口腔科 · 09:20'), findsOneWidget);
    for (final gone in ['内科', '妇科', '眼科']) {
      expect(find.textContaining(gone), findsNothing);
    }
  });

  testWidgets('没挂过号：不去取', (tester) async {
    await _show(tester, hospital: [hospitalOn(2, 15, '外科')], inHand: const {});
    final container = ProviderScope.containerOf(tester.element(find.byType(TodayNow)));
    expect(container.read(hospitalBookingsProvider.exists), isFalse);
  });

  testWidgets('没用过访客预约：不去取', (tester) async {
    await _show(tester, visitors: [visitorToday()], inHand: const {});
    expect(find.text('王思远'), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(TodayNow)));
    expect(container.read(visitorBookingsProvider.exists), isFalse);
  });

  LibraryLoan loan(String title, int day) =>
      LibraryLoan(loanId: title, recordId: '1', title: title, due: DateTime(2026, 12, day));

  testWidgets('用过图书馆：逾期、今天、明天到期的书各出一张卡，同一天的合成一张；后天的不说', (tester) async {
    await _show(tester,
        loans: [loan('乡土中国', 1), loan('机器学习', 3), loan('刑法学', 3), loan('万历十五年', 4)],
        inHand: const {},
        prefs: {LibraryKeys.used: true});
    expect(find.text('还书 · 已逾期'), findsOneWidget);
    expect(find.text('乡土中国'), findsOneWidget);
    expect(find.text('还书 · 明天'), findsOneWidget);
    expect(find.text('机器学习等 2 本'), findsOneWidget);
    expect(find.text('万历十五年'), findsNothing);
  });

  testWidgets('没用过图书馆：不去取在借的书', (tester) async {
    await _show(tester, loans: [loan('机器学习', 3)], inHand: const {});
    expect(find.text('机器学习'), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(TodayNow)));
    expect(container.read(libraryLoansProvider.exists), isFalse);
  });

  testWidgets('在 App 里提交过报修：上次在报修页看过以来办结的出一张卡', (tester) async {
    RepairTicket ticket(RepairState state) => RepairTicket(
          kind: RepairKind.network,
          entityId: 'e1',
          processId: 'p1',
          formNo: 'f1',
          state: state,
          created: DateTime(2026, 11, 28),
          webUrl: Uri.parse('https://example.invalid/p1'),
        );
    await _show(tester, repairs: [ticket(RepairState.done)], inHand: const {}, prefs: {
      RepairKeys.submitted: true,
      PrefsWatchStore.key('repair', repairSeenCursor): jsonEncode(cursorOf([ticket(RepairState.processing)])),
    });

    expect(find.text('报修 · 已办结'), findsOneWidget);
    expect(find.text('网络'), findsOneWidget);
  });

  testWidgets('还在处理的报修一直在，第一行写处理中（学校不给预计时间，不写）', (tester) async {
    final processing = RepairTicket(
      kind: RepairKind.card,
      entityId: 'e2',
      processId: 'p2',
      formNo: 'f2',
      state: RepairState.processing,
      created: DateTime(2026, 11, 30),
      webUrl: Uri.parse('https://example.invalid/p2'),
    );
    await _show(tester, repairs: [processing], inHand: const {}, prefs: {
      RepairKeys.submitted: true,
      PrefsWatchStore.key('repair', repairSeenCursor): jsonEncode(cursorOf([processing])),
    });

    expect(find.text('报修 · 处理中'), findsOneWidget);
  });

  testWidgets('此刻替没放的余额说话时不订阅它：过期以后回到页面，不为它重取', (tester) async {
    var now = DateTime.now();
    var calls = 0;
    final visible = ValueNotifier(true);
    final warm = ValueNotifier(true);
    final layout = jsonEncode([
      const TileSlot(key: 'grades', members: ['grades'], rect: GridRect('grades', 0, 0, 1, 1)).toJson(),
    ]);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(_Prefs({todayTilesKey: layout})),
        sourceClockProvider.overrideWithValue(() => now),
        cardAccountProvider.overrideWith((ref) => ref.source(Sources.cardAccount, () async {
              calls++;
              return _account(430);
            })),
        dormPowerProvider.overrideWith((ref) => Completer<DormPower>().future),
        evaluationReminderProvider.overrideWith((ref) async => null),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: visible,
            builder: (context, on, _) => TickerMode(
              enabled: on,
              child: Column(children: [
                TodayNow(nav: TodayNav(openCard: () {}, openTimetable: () {}), onShown: (_) {}),
                ValueListenableBuilder(
                  valueListenable: warm,
                  builder: (context, on, _) => on
                      ? Consumer(builder: (context, ref, _) {
                          ref.watch(cardAccountProvider);
                          return const SizedBox.shrink();
                        })
                      : const SizedBox.shrink(),
                ),
              ]),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    warm.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('¥4.30'), findsOneWidget);
    expect(calls, 1);

    visible.value = false;
    await tester.pump();
    now = now.add(const Duration(hours: 2));
    visible.value = true;
    await tester.pump();
    await tester.pump();
    final container = ProviderScope.containerOf(tester.element(find.byType(TodayNow)));
    container.read(sourceLedgerProvider.notifier).revalidate();
    await tester.pump();
    await tester.pump();
    expect(calls, 1);
  });
}
