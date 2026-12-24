import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/background/refresh.dart';
import 'package:rucgo/background/refresh_log.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/widgets/widget_snapshot.dart';

import 'support/reminders.dart';

/// 2026-11-30 星期一 09:30。
final now = DateTime(2026, 11, 30, 9, 30);

ReminderScheduler _scheduler(FakeNotifications port, MemoryPrefs prefs, {DateTime? at}) =>
    ReminderScheduler(
      port: port,
      settings: ReminderSettings(prefs),
      locale: () => const Locale('zh'),
      clock: () => at ?? now,
    );

ScheduleEvent _class(String title, DateTime from, DateTime to, {int category = scheduleClassCategory}) =>
    ScheduleEvent(
      title: title,
      location: '公教二 2101',
      note: '',
      category: '',
      categoryId: category,
      from: from,
      to: to,
    );

Reservation _reservation(DateTime date, int fromHour, {int status = 0}) => Reservation(
      site: librarySite,
      id: '$date$fromHour',
      roomName: '图书馆研讨室 A302',
      date: date,
      from: Duration(hours: fromHour),
      to: Duration(hours: fromHour + 2),
      status: status,
      statusText: '',
      signText: '',
    );

CardAccount _account(int cents) => CardAccount(
      balance: cents,
      statusLabel: '正常',
      validUntil: DateTime(2030),
      lastTradeAt: null,
      serial: 'x',
      holder: 'x',
      kind: 'x',
    );

/// 门户：取日程时会话失效。走真的日程 provider，看错误能不能原样传到取数那一层。
class _ExpiredPortal implements PortalRepository {
  @override
  Future<List<ScheduleDay>> schedule({required DateTime from, required DateTime to}) async =>
      throw SessionExpired(portalSystem, portalSystem.probe, portalSystem.probe);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

/// 层次不明的身份：没有成绩可取，测试不必再造成绩。
const _account0 = Account(
  identities: [
    Identity(code: '1', name: '甲', category: '学生', alumni: false, orgCode: '', orgName: ''),
  ],
  currentCode: '1',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 记下写给桌面小组件的每个键。
  final widgetWrites = <String, Object?>{};
  setUp(() {
    widgetWrites.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('home_widget'), (call) async {
      if (call.method == 'saveWidgetData') {
        final args = call.arguments as Map;
        widgetWrites[args['id'] as String] = args['data'];
      }
      return true;
    });
  });

  group('后台取一遍', () {
    ProviderContainer container(FakeNotifications port, {required Object? Function() card}) =>
        ProviderContainer(retry: (_, _) => null, overrides: [
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          reminderSchedulerProvider.overrideWithValue(_scheduler(port, MemoryPrefs())),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          accountProvider.overrideWith((ref) async => _account0),
          scheduleOutlookProvider.overrideWith((ref) async => const ScheduleOutlook(allDay: [], remaining: [])),
          cardAccountProvider.overrideWith((ref) async => card() as CardAccount),
          dormPowerProvider.overrideWith((ref) async => const DormPower(null, null)),
          myReservationsProvider.overrideWith((ref) async => const []),
          hallApplicationsProvider.overrideWith((ref) async => const []),
          repairTicketsProvider.overrideWith((ref) async => const []),
        ]);

    test('报修：有没办完的才取', () async {
      Future<int> fetches(Map<String, Object> saved) async {
        var fetched = 0;
        final c = ProviderContainer(retry: (_, _) => null, overrides: [
          preferencesProvider.overrideWithValue(MemoryPrefs(saved)),
          reminderSchedulerProvider.overrideWithValue(_scheduler(FakeNotifications(), MemoryPrefs())),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          repairTicketsProvider.overrideWith((ref) async {
            fetched++;
            return const [];
          }),
        ]);
        addTearDown(c.dispose);
        await builtinRefreshSteps.firstWhere((s) => s.id == 'repairs').run(c);
        return fetched;
      }

      expect(await fetches({}), 0);
      expect(await fetches({RepairKeys.submitted: true, RepairKeys.pending: false}), 0);
      expect(await fetches({RepairKeys.submitted: true, RepairKeys.pending: true}), 1);
      // 升级前报过修、没记过有没有办完的。
      expect(await fetches({RepairKeys.submitted: true}), 1);
    });

    test('都取到了就是 done', () async {
      final c = container(FakeNotifications(), card: () => _account(1000));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.done);
    });

    test('登录失效：发一条通知，小组件记下要登录，后面的不再取', () async {
      final port = FakeNotifications();
      final c = container(port,
          card: () => throw SessionExpired(smartcardSystem, smartcardSystem.probe, smartcardSystem.probe));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.signInNeeded);
      expect(port.notices.single.$1, '需要重新登录');
      expect(widgetWrites[SnapshotKeys.signIn], isNotNull);
    });

    test('取日程时会话失效：同样认出来、发通知，不当成没见过的错', () async {
      final port = FakeNotifications();
      final c = ProviderContainer(retry: (_, _) => null, overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        reminderSchedulerProvider.overrideWithValue(_scheduler(port, MemoryPrefs())),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        accountProvider.overrideWith((ref) async => _account0),
        portalRepositoryProvider.overrideWithValue(_ExpiredPortal()),
      ]);
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.signInNeeded);
      expect(port.notices.single.$1, '需要重新登录');
    });

    test('App 被打开了：下一步之前停下，让给前台', () async {
      final c = container(FakeNotifications(), card: () => throw StateError('不该取到这一步'));
      addTearDown(c.dispose);
      var steps = 0;
      expect(await refreshAll(c, yieldTo: () => steps++ >= 1), RefreshOutcome.yielded);
    });

    test('连不上：不发通知，等下一次', () async {
      final port = FakeNotifications();
      final c = container(port,
          card: () => throw DioException(
              requestOptions: RequestOptions(), type: DioExceptionType.connectionError));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.offline);
      expect(port.notices, isEmpty);
    });

    test('校园卡维护时段（SystemClosed）：跳过余额，继续取其余系统', () async {
      final c = container(FakeNotifications(),
          card: () => throw SystemClosed('维护中', Uri.parse('https://smartcard.ruc.edu.cn/closed')));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.done);
    });

    test('没见过的错照原样抛', () async {
      final c = container(FakeNotifications(), card: () => throw const FormatException('坏了'));
      addTearDown(c.dispose);
      await expectLater(refreshAll(c), throwsFormatException);
    });
  });

  group('新成绩', () {
    test('写课程名、不写分数，点开去成绩页', () async {
      final port = FakeNotifications();
      final handled = await _scheduler(port, MemoryPrefs()).notifyGrades(['数值分析', '并行计算']);
      expect(handled, isTrue);
      final shown = port.shown.single;
      expect(shown.title, '2 门课程有新成绩');
      expect(shown.body, '数值分析、并行计算');
      expect(shown.target, isA<OpenGrades>());
    });

    test('关了开关算交代过，不发；没有通知权限发不出去，等有了权限再说', () async {
      final port = FakeNotifications();
      final prefs = MemoryPrefs({ReminderKeys.on(ReminderKind.grades): false});
      expect(await _scheduler(port, prefs).notifyGrades(['数值分析']), isTrue);
      expect(port.shown, isEmpty);

      port.allowed = false;
      expect(await _scheduler(port, MemoryPrefs()).notifyGrades(['数值分析']), isFalse);
      expect(port.shown, isEmpty);
    });

    test('新加的这一类排在最后，前几类的编号段不变', () {
      expect(ReminderKind.classes.idBase, 100000);
      expect(ReminderKind.power.idBase, 500000);
      expect(ReminderKind.grades.idBase, 600000);
      expect(ReminderKind.grades.timed, isFalse);
    });
  });

  group('申请有结果', () {
    test('一项写事项名与状态，几项写项数；点开去我的申请', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      await scheduler.notifyApplications([(name: '研究生在读证明', status: '已办结')]);
      expect((port.shown.last.title, port.shown.last.body), ('研究生在读证明', '已办结'));
      expect(port.shown.last.target, isA<OpenApplications>());
      await scheduler.notifyApplications([
        (name: '研究生在读证明', status: '已办结'),
        (name: '学生证补办', status: '已退回'),
      ]);
      expect((port.shown.last.title, port.shown.last.body), ('2 项申请有结果', '研究生在读证明、学生证补办'));
    });
  });

  test('余额低的通知带「充值」按钮，电量低的带「缴电费」；按钮的去向原样往返', () {
    final l10n = lookupL10n(const Locale('zh'));
    final balance = balanceReminder(l10n, cents: 1240, below: 2000, now: now);
    expect(balance.actions.single.label, '充值');
    expect(ReminderTarget.decode(balance.actions.single.target.encode()), isA<OpenTopUp>());
    final power = powerReminder(l10n, kwh: 7.5, below: 10, now: now);
    expect(power.actions.single.label, '缴电费');
    expect(ReminderTarget.decode(power.actions.single.target.encode()), isA<OpenPayElectricity>());
  });

  group('登录失效的通知', () {
    test('一天只发一次；又取到数据之后，再失效照样发', () async {
      final port = FakeNotifications();
      final prefs = MemoryPrefs();
      final scheduler = _scheduler(port, prefs);
      await scheduler.noticeSignIn(secondFactor: false);
      await scheduler.noticeSignIn(secondFactor: false);
      expect(port.notices, [('需要重新登录', '余额、电量与成绩暂停更新')]);

      await scheduler.signedIn();
      await scheduler.noticeSignIn(secondFactor: true);
      expect(port.notices.last, ('需要完成身份验证', '验证后恢复更新'));
    });

    test('第二天再发', () async {
      final port = FakeNotifications();
      final prefs = MemoryPrefs();
      await _scheduler(port, prefs).noticeSignIn(secondFactor: false);
      await _scheduler(port, prefs, at: now.add(const Duration(days: 1))).noticeSignIn(secondFactor: false);
      expect(port.notices.length, 2);
    });

    test('点开去登录；与提醒共用一套去向', () {
      expect(ReminderTarget.decode(const OpenSignIn().encode()), isA<OpenSignIn>());
    });
  });

  group('小组件快照', () {
    test('课程：只要课表那一类、有时刻的；换成课程名，带两套主题的颜色', () {
      final day = DateTime(2026, 11, 30);
      final snapshot = classesSnapshot([
        ScheduleDay(day: day, events: [
          _class('并行计算01', DateTime(2026, 11, 30, 10), DateTime(2026, 11, 30, 11, 50)),
          _class('校历', day, day.add(const Duration(days: 1)), category: 1),
        ]),
      ], {'并行计算01': (course: '并行计算', tint: 3)}, now);
      final events = ((snapshot['days']! as List).single as Map)['events'] as List;
      final lesson = events.single as Map;
      expect(lesson['title'], '并行计算');
      expect(lesson['from'], DateTime(2026, 11, 30, 10).millisecondsSinceEpoch);
      expect((lesson['tint'] as Map).keys, {'light', 'onLight', 'dark', 'onDark'});
      expect(snapshot['at'], now.millisecondsSinceEpoch);
    });

    test('课程：每节课的上下课、每天零点重画', () {
      final day = DateTime(2026, 11, 30);
      final snapshot = classesSnapshot([
        ScheduleDay(day: day, events: [
          _class('并行计算01', DateTime(2026, 11, 30, 10), DateTime(2026, 11, 30, 11, 50)),
        ]),
        ScheduleDay(day: DateTime(2026, 12, 1), events: const []),
      ], const {}, now);
      expect(classesRedrawTimes(snapshot), [
        day,
        DateTime(2026, 11, 30, 10),
        DateTime(2026, 11, 30, 11, 50),
        DateTime(2026, 12, 1),
      ]);
    });

    test('自己添加的日程：没结束的都写，全天的标出来；起止时刻重画', () {
      AgendaEvent event(String title, DateTime from, DateTime to, {bool allDay = false}) => AgendaEvent(
            id: title,
            title: title,
            source: AgendaSource.personal,
            kind: EventKind.other,
            start: from,
            end: to,
            allDay: allDay,
          );
      final snapshot = eventsSnapshot([
        event('晨会', DateTime(2026, 11, 30, 8), DateTime(2026, 11, 30, 9)),
        event('组会', DateTime(2026, 11, 30, 15), DateTime(2026, 11, 30, 16)),
        event('开题', DateTime(2026, 12, 1), DateTime(2026, 12, 2), allDay: true),
      ], now);
      final items = (snapshot['items']! as List).cast<Map<String, Object?>>();
      expect([for (final i in items) (i['title'], i['place'], i['allDay'])], [('组会', '', false), ('开题', '', true)]);
      expect(itemsRedrawTimes(snapshot).first, DateTime(2026, 11, 30, 15));
    });

    test('预约：只留有效、还没结束的，早的在前', () {
      final snapshot = reservationsSnapshot([
        _reservation(DateTime(2026, 12, 2), 15),
        _reservation(DateTime(2026, 11, 30), 14),
        _reservation(DateTime(2026, 11, 30), 7), // 9:00 已经结束
        _reservation(DateTime(2026, 12, 1), 10, status: 1), // 已取消
      ], now);
      final items = [for (final i in snapshot['items']! as List) (i as Map)['from']];
      expect(items, [
        DateTime(2026, 11, 30, 14).millisecondsSinceEpoch,
        DateTime(2026, 12, 2, 15).millisecondsSinceEpoch,
      ]);
    });

    test('点开小组件的地址解回通知的去向，认不出的抛', () {
      final uri = Uri(scheme: 'rucgo', host: 'open', queryParameters: {'to': '["payCode"]'});
      expect(widgetTarget(uri), isA<OpenPayCode>());
      expect(() => widgetTarget(Uri.parse('rucgo://elsewhere')), throwsFormatException);
    });
  });
}
