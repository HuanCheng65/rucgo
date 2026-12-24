import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/background/refresh.dart';
import 'package:rucgo/background/refresh_log.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/reminders/reminder_observer.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';

import 'support/reminders.dart';

final zh = lookupL10n(const Locale('zh'));

/// 2026-11-30 星期一 09:30。
final now = DateTime(2026, 11, 30, 9, 30);

Exam _exam(String time, {String course = '数值分析', String? room = '明德楼 0302', String? seat = '23'}) => Exam(
      course: course,
      time: time,
      session: '第一周上午',
      weekday: examSlot(time)?.day.weekday ?? 4,
      room: room,
      seat: seat,
      className: null,
      conflict: false,
    );

const _batch = ExamBatch(id: '1', term: '2026-2027-1', name: '期末考试', note: null);

ReminderScheduler _scheduler(FakeNotifications port, MemoryPrefs prefs) => ReminderScheduler(
      port: port,
      settings: ReminderSettings(prefs),
      locale: () => const Locale('zh'),
      clock: () => now,
    );

/// 只看得到 [webView] 的会话管理：取数这一层只问它碰不碰得了 WebView。
class _Sessions implements SessionManager {
  _Sessions({required this.webView});

  @override
  final bool webView;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

Account _account(String levelText) => Account(
      identities: [
        Identity(
            code: '1', name: '甲', category: '学生', alumni: false, orgCode: '', orgName: '', levelText: levelText),
      ],
      currentCode: '1',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('读考试时间', () {
    test('认几种猜得到的写法，取日期加其后第一个时刻', () {
      final at = DateTime(2026, 12, 25, 8, 30);
      for (final text in [
        '2026-12-25 08:30-10:30',
        '2026/12/25 08:30~10:30',
        '2026.12.25 08:30-10:30',
        '2026年12月25日(星期四) 08:30-10:30',
        '2026年12月25日 星期四 08:30--10:30',
        '2026-12-25(周四)08:30-10:30',
        '2026-12-25（周四）08：30-10：30',
        ' 2026 - 12 - 25  08 : 30 ',
        '2026-12-25 08:30',
      ]) {
        expect(examStart(_exam(text)), at, reason: text);
      }
    });

    test('月、日、时可以是一位数', () {
      expect(examStart(_exam('2027-1-5 8:00-10:00')), DateTime(2027, 1, 5, 8));
      expect(examStart(_exam('2027年1月5日 14:00-16:00')), DateTime(2027, 1, 5, 14));
    });

    test('前面有别的字也认', () {
      expect(examStart(_exam('第17周 星期四 2026-12-24 14:00-16:00')), DateTime(2026, 12, 24, 14));
    });

    test('读不出就是 null：没有日期、没有时刻、日期或时刻不成立', () {
      for (final text in [
        '',
        '待定',
        '第一周上午',
        '08:30-10:30',
        '2026-12-25',
        '2026-12-25 上午',
        '12-25 08:30-10:30',
        '2026-02-30 08:30-10:30',
        '2026-13-01 08:30-10:30',
        '2026-12-25 24:00-10:30',
        '2026-12-25 08:60-10:30',
      ]) {
        expect(examStart(_exam(text)), isNull, reason: text);
      }
    });

    test('时刻在日期之前的不算：只认日期之后的', () {
      expect(examStart(_exam('08:30 2026-12-25')), isNull);
    });
  });

  group('考试提醒', () {
    final exams = [
      _exam('2026-12-03 08:30-10:30'),
      _exam('2026年12月1日(星期二) 14:00-16:00', course: '并行计算', room: '公教二 2101', seat: null),
    ];

    test('每场两条：前一晚 20:00 与开考前；按时刻排、编号连着', () {
      final plan = planExams(l10n: zh, exams: exams, lead: const Duration(hours: 1), now: now);
      expect([for (final r in plan) r.at], [
        DateTime(2026, 11, 30, 20),
        DateTime(2026, 12, 1, 13),
        DateTime(2026, 12, 2, 20),
        DateTime(2026, 12, 3, 7, 30),
      ]);
      expect([for (final r in plan) r.id], [for (var n = 0; n < 4; n++) ReminderKind.exams.idBase + n]);
      expect({for (final r in plan) r.kind}, {ReminderKind.exams});
    });

    test('文案：前一晚写「明天」与考场座位，开考前加提前量；点开去考试安排', () {
      final plan = planExams(l10n: zh, exams: [exams.first], lead: const Duration(hours: 1), now: now);
      final [eve, before] = plan;
      expect(eve.title, '明天 08:30 数值分析');
      expect(eve.body, '明德楼 0302 · 座位 23');
      expect(before.title, '08:30 数值分析');
      expect(before.body, '明德楼 0302 · 座位 23 · 1 小时后开考');
      expect(eve.target, isA<OpenExams>());
      expect(before.target, isA<OpenExams>());
    });

    test('考场、座位缺哪项省哪项；都没有时前一晚写「考场尚未安排」', () {
      Reminder eve(Exam e) => planExams(l10n: zh, exams: [e], lead: const Duration(minutes: 30), now: now).first;
      Reminder before(Exam e) => planExams(l10n: zh, exams: [e], lead: const Duration(minutes: 30), now: now).last;
      const time = '2026-12-03 08:30-10:30';

      final noSeat = _exam(time, seat: null);
      expect((eve(noSeat).body, before(noSeat).body), ('明德楼 0302', '明德楼 0302 · 30 分钟后开考'));
      final noRoom = _exam(time, room: null);
      expect((eve(noRoom).body, before(noRoom).body), ('座位 23', '座位 23 · 30 分钟后开考'));
      final neither = _exam(time, room: null, seat: null);
      expect((eve(neither).body, before(neither).body), ('考场尚未安排', '30 分钟后开考'));
    });

    test('已过的时刻不排：今晚 20:00 前一晚那条已过，开考前那条照排', () {
      // 明天上午的考试，此刻是今晚 21:00。
      final plan = planExams(
        l10n: zh,
        exams: [_exam('2026-12-01 08:30-10:30')],
        lead: const Duration(hours: 2),
        now: DateTime(2026, 11, 30, 21),
      );
      expect(plan.single.at, DateTime(2026, 12, 1, 6, 30));
      expect(plan.single.title, '08:30 数值分析');
    });

    test('考完或开考前那一刻已过的不排；恰好此刻的也不排', () {
      final plan = planExams(
        l10n: zh,
        exams: [_exam('2026-11-29 08:30-10:30'), _exam('2026-11-30 10:30-12:30')],
        lead: const Duration(hours: 1),
        now: now,
      );
      expect(plan, isEmpty);
    });

    test('时间读不出的那场不排，其余照排', () {
      final plan = planExams(
        l10n: zh,
        exams: [_exam('待定', course: '学术写作'), exams.first],
        lead: const Duration(hours: 1),
        now: now,
      );
      expect(plan.length, 2);
      expect(plan.every((r) => r.title.endsWith('数值分析')), isTrue);
    });

    test('零点后不久开考：提前两小时也在前一晚 20:00 之后，两条都排', () {
      final plan = planExams(
          l10n: zh, exams: [_exam('2026-12-03 00:30-02:30')], lead: const Duration(hours: 2), now: now);
      expect([for (final r in plan) r.at], [DateTime(2026, 12, 2, 20), DateTime(2026, 12, 2, 22, 30)]);
    });

    test('每月第一天的考试，前一晚落在上个月最后一天', () {
      final plan = planExams(
          l10n: zh, exams: [_exam('2027-01-01 09:00-11:00')], lead: const Duration(hours: 1), now: now);
      expect(plan.first.at, DateTime(2026, 12, 31, 20));
    });
  });

  group('种类与去向', () {
    test('考试按时刻提醒，编号段 800000 起，前几类不变', () {
      expect(ReminderKind.exams.timed, isTrue);
      expect(ReminderKind.exams.idBase, 800000);
      expect(ReminderKind.applications.idBase, 700000);
      expect(
        [for (final k in ReminderKind.values) if (k.timed) k],
        [
          ReminderKind.classes,
          ReminderKind.reservations,
          ReminderKind.activities,
          ReminderKind.exams,
          ReminderKind.events,
          ReminderKind.todos,
          ReminderKind.library,
        ],
      );
    });

    test('「需要重新登录」那条的编号不落在任何一类的编号段里', () {
      for (final kind in ReminderKind.values) {
        expect(kind.owns(signInNoticeId), isFalse, reason: kind.name);
      }
    });

    test('点开去考试安排，去向原样往返', () {
      expect(ReminderTarget.decode(const OpenExams().encode()), isA<OpenExams>());
    });

    test('提前量三档，默认 1 小时', () {
      expect(ReminderKind.exams.leads,
          const [Duration(minutes: 30), Duration(hours: 1), Duration(hours: 2)]);
      expect(ReminderKind.exams.initialLead, const Duration(hours: 1));
      expect(ReminderKind.exams.initiallyOn, isTrue);
    });
  });

  group('排程器', () {
    test('取到考试：排上；改提前量按新的重排；关掉就撤', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      await scheduler.syncExams([_exam('2026-12-03 08:30-10:30'), _exam('待定')]);
      expect([for (final r in port.pending.values) r.at], [DateTime(2026, 12, 2, 20), DateTime(2026, 12, 3, 7, 30)]);

      await scheduler.setLead(ReminderKind.exams, const Duration(minutes: 30));
      expect([for (final r in port.pending.values) r.at], [DateTime(2026, 12, 2, 20), DateTime(2026, 12, 3, 8)]);

      await scheduler.setOn(ReminderKind.exams, false);
      expect(port.pending, isEmpty);
    });

    test('别处取到考试安排时，旁观者把各批次摊平交给排程器', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      final container = ProviderContainer(
        observers: [ReminderObserver(scheduler, classesChanged: (_) async {})],
        retry: (_, _) => null,
        overrides: [
          reminderSchedulerProvider.overrideWithValue(scheduler),
          examsProvider.overrideWith((ref) async => [
                (_batch, [_exam('2026-12-03 08:30-10:30')]),
                (_batch, [_exam('2026-12-04 14:00-16:00', course: '并行计算')]),
              ]),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(examsProvider, (_, _) {});
      addTearDown(sub.close);
      await container.read(examsProvider.future);
      await pumpEventQueue();

      expect(port.pending.length, 4);
      expect(port.pending.values.last.title, '14:00 并行计算');
    });
  });

  group('定时取数里的考试', () {
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('home_widget'), (call) async => true);
    });

    ProviderContainer container(
      FakeNotifications port, {
      required String level,
      required bool webView,
      required Future<List<(ExamBatch, List<Exam>)>> Function() exams,
    }) {
      final scheduler = _scheduler(port, MemoryPrefs());
      return ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            preferencesProvider.overrideWithValue(MemoryPrefs()),
            reminderSchedulerProvider.overrideWithValue(scheduler),
            taskStoreProvider.overrideWithValue(MemoryTaskStore()),
            sessionManagerProvider.overrideWithValue(_Sessions(webView: webView)),
            accountProvider.overrideWith((ref) async => _account(level)),
            scheduleOutlookProvider.overrideWith((ref) async => const ScheduleOutlook(allDay: [], remaining: [])),
            cardAccountProvider.overrideWith((ref) async => CardAccount(
                  balance: 10000,
                  statusLabel: '正常',
                  validUntil: DateTime(2030),
                  lastTradeAt: null,
                  serial: 'x',
                  holder: 'x',
                  kind: 'x',
                )),
            dormPowerProvider.overrideWith((ref) async => const DormPower(null, null)),
            myReservationsProvider.overrideWith((ref) async => const []),
            hallApplicationsProvider.overrideWith((ref) async => const []),
            repairTicketsProvider.overrideWith((ref) async => const []),
            examsProvider.overrideWith((ref) => exams()),
          ],
        );
    }

    // 取到以后交给排程器是旁观者的事，见上面「旁观者把各批次摊平」；这里只看取没取。
    test('前台、本科：取考试安排', () async {
      var fetched = 0;
      final c = container(FakeNotifications(), level: '本科', webView: true, exams: () async {
        fetched++;
        return [(_batch, [_exam('2026-12-03 08:30-10:30')])];
      });
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.done);
      expect(fetched, 1);
    });

    test('后台（不碰 WebView）不取：教务凭据取不到', () async {
      final c = container(FakeNotifications(),
          level: '本科', webView: false, exams: () => throw StateError('后台不该取考试安排'));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.done);
    });

    test('不是本科身份不取：考试只在本科教务里排', () async {
      // 研究生那一支还要取成绩，与这里无关，用层次认不出的身份代替。
      final c = container(FakeNotifications(),
          level: '其他', webView: true, exams: () => throw StateError('非本科身份不该取考试安排'));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.done);
    });

    test('教务登录态没了：这次不更新考试，不发「需要重新登录」', () async {
      final port = FakeNotifications();
      final c = container(port,
          level: '本科',
          webView: true,
          exams: () async =>
              throw SessionExpired(undergraduateSystem, undergraduateSystem.probe, undergraduateSystem.probe));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.done);
      expect(port.notices, isEmpty);
    });

    test('取考试时门户失效：照常发「需要重新登录」', () async {
      final port = FakeNotifications();
      final c = container(port,
          level: '本科',
          webView: true,
          exams: () async => throw SessionExpired(portalSystem, portalSystem.probe, portalSystem.probe));
      addTearDown(c.dispose);
      expect(await refreshAll(c), RefreshOutcome.signInNeeded);
      expect(port.notices.single.$1, '需要重新登录');
    });
  });
}
