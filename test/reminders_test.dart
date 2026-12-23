import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_observer.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/reminders/reminder_thresholds.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_repository.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';

import 'support/reminders.dart';

final zh = lookupL10n(const Locale('zh'));

/// 2026-11-30 星期一 09:30。
final now = DateTime(2026, 11, 30, 9, 30);

ScheduleEvent _event(String title, DateTime from, DateTime to,
        {int category = scheduleClassCategory, String location = ''}) =>
    ScheduleEvent(
      title: title,
      location: location,
      note: '',
      category: '',
      categoryId: category,
      from: from,
      to: to,
    );

DateTime _at(int day, int hour, [int minute = 0]) => DateTime(2026, 11, day, hour, minute);

Reservation _reservation(String id, DateTime date, int fromHour, {int status = 0}) => Reservation(
      site: librarySite,
      id: id,
      roomName: '图书馆研讨室 A302',
      date: date,
      from: Duration(hours: fromHour),
      to: Duration(hours: fromHour + 2),
      status: status,
      statusText: '',
      signText: '',
    );

JoinedActivity _activity(int id, DateTime begin, {String location = '明德主楼 0302'}) => JoinedActivity(
      id: id,
      name: '学术讲座：数据要素市场',
      begin: begin,
      end: begin.add(const Duration(hours: 2)),
      location: location,
      type: const ActivityType(95, 22, 108),
      poster: null,
    );

class _Booking implements BookingRepository {
  _Booking(this.records);

  final Map<BookingSite, List<Reservation>> records;

  @override
  Future<List<Reservation>> reservations(BookingSite site, {int page = 1, int pageSize = 20}) async =>
      records[site] ?? const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _Card implements SmartcardRepository {
  _Card(this.cents);

  final int cents;

  @override
  Future<CardAccount> account() async => CardAccount(
        balance: cents,
        statusLabel: '正常',
        validUntil: DateTime(2030),
        lastTradeAt: null,
        serial: 'x',
        holder: 'x',
        kind: 'x',
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

ReminderScheduler _scheduler(FakeNotifications port, MemoryPrefs prefs) => ReminderScheduler(
      port: port,
      settings: ReminderSettings(prefs),
      locale: () => const Locale('zh'),
      clock: () => now,
    );

void main() {
  test('旧版的「上课期间不通知」：新键没写过就沿用旧值，旧键删掉；新键写过的不覆盖', () async {
    final prefs = MemoryPrefs({ReminderKeys.legacyQuietInClass: false});
    await ReminderSettings(prefs).migrate();
    expect(ReminderSettings(prefs).quietInClass, false);
    expect(prefs.values.containsKey(ReminderKeys.legacyQuietInClass), false);

    final written = MemoryPrefs({ReminderKeys.legacyQuietInClass: false, ReminderKeys.quietInClass: true});
    await ReminderSettings(written).migrate();
    expect(ReminderSettings(written).quietInClass, true);
    expect(written.values.containsKey(ReminderKeys.legacyQuietInClass), false);
  });

  group('上课前', () {
    final days = [
      ScheduleDay(day: DateTime(2026, 11, 30), events: [
        // 校历的整天事项、个人日程都不提醒。
        _event('第 13 周', _at(30, 0), DateTime(2026, 11, 30, 23, 59), category: -5),
        _event('网络与通信01', _at(30, 8), _at(30, 9, 50), location: '公教一 1302'),
        _event('并行计算01', _at(30, 10), _at(30, 11, 50), location: '公教二 2101'),
        _event('组会', _at(30, 15), _at(30, 16), category: 0),
      ]),
      ScheduleDay(day: DateTime(2026, 12, 1), events: [
        _event('学术写作01', DateTime(2026, 12, 1, 18), DateTime(2026, 12, 1, 19, 50)),
      ]),
    ];

    test('只排课表那一类、提醒时刻还没过的，开课前按提前量', () {
      final plan = planClasses(
        l10n: zh,
        days: days,
        courseNames: {'并行计算01': '并行计算'},
        lead: const Duration(minutes: 10),
        now: now,
      );
      expect([for (final r in plan) r.at], [_at(30, 9, 50), DateTime(2026, 12, 1, 17, 50)]);
      expect(plan.first.title, '10:00 并行计算');
      expect(plan.first.body, '公教二 2101 · 10 分钟后上课');
      // 查不到课程名就用日程里的标题；没有地点就只写提前量。
      expect(plan.last.title, '18:00 学术写作01');
      expect(plan.last.body, '10 分钟后上课');
      expect(plan.first.target, isA<OpenTimetable>());
      expect([for (final r in plan) r.id], [ReminderKind.classes.idBase, ReminderKind.classes.idBase + 1]);
    });

    test('提前量拉长后，原本还来得及的也可能已经过了', () {
      final plan = planClasses(
          l10n: zh, days: days, courseNames: const {}, lead: const Duration(minutes: 30), now: now);
      expect(plan.first.at, DateTime(2026, 12, 1, 17, 30));
    });
  });

  test('预约开始前：只排还有效的，按日期加起始时刻', () {
    final plan = planReservations(
      l10n: zh,
      records: [
        _reservation('a', DateTime(2026, 11, 30), 10),
        _reservation('b', DateTime(2026, 11, 30), 15, status: 1),
        _reservation('c', DateTime(2026, 11, 29), 15),
        _reservation('d', DateTime(2026, 12, 2), 8),
      ],
      lead: const Duration(minutes: 30),
      now: now,
    );
    // a 的提醒时刻正是此刻，b 已取消，c 已过去。
    expect(plan.single.at, DateTime(2026, 12, 2, 7, 30));
    expect(plan.single.title, '08:00 图书馆研讨室 A302');
    expect(plan.single.body, '30 分钟后开始');
  });

  test('提醒时刻恰好是此刻的不排：系统闹钟不收已经到了的时刻', () {
    final plan = planReservations(
      l10n: zh,
      records: [_reservation('a', DateTime(2026, 11, 30), 10)],
      lead: const Duration(minutes: 30),
      now: now,
    );
    expect(plan, isEmpty);
  });

  test('活动开始前：提前一天写「1 天后开始」，地点在后；点开去那个活动', () {
    final plan = planActivities(
      l10n: zh,
      joined: [
        _activity(7, DateTime(2026, 12, 1, 19)),
        _activity(8, _at(29, 19)),
        _activity(9, DateTime(2026, 12, 3, 19), location: ''),
      ],
      lead: const Duration(days: 1),
      now: now,
    );
    expect([for (final r in plan) r.at], [_at(30, 19), DateTime(2026, 12, 2, 19)]);
    expect(plan.first.title, '19:00 学术讲座：数据要素市场');
    expect(plan.first.body, '1 天后开始 · 明德主楼 0302');
    expect(plan.last.body, '1 天后开始');
    final target = ReminderTarget.decode(plan.first.target.encode());
    expect(target, isA<OpenActivity>().having((t) => t.id, 'id', 7).having((t) => t.name, 'name', '学术讲座：数据要素市场'));
  });

  test('提前量的说法', () {
    expect(reminderLeadText(zh, const Duration(minutes: 15)), '15 分钟');
    expect(reminderLeadText(zh, const Duration(hours: 2)), '2 小时');
    expect(reminderLeadText(zh, const Duration(days: 1)), '1 天');
  });

  test('活动名里有什么字符，去向都原样往返', () {
    const target = OpenActivity(3, '讲座\n第二行 "引号"');
    final back = ReminderTarget.decode(target.encode()) as OpenActivity;
    expect((back.id, back.name), (3, '讲座\n第二行 "引号"'));
  });

  test('通知去向原样往返，认不出的抛', () {
    for (final t in const [OpenTimetable(), OpenReservations(), OpenCard(), OpenElectricity()]) {
      expect(ReminderTarget.decode(t.encode()).runtimeType, t.runtimeType);
    }
    expect(() => ReminderTarget.decode('grades'), throwsFormatException);
  });

  test('按时刻的提醒带作废时刻：开课就作废，去向照样读得出', () {
    int until(Reminder r) => (jsonDecode(r.payload) as Map<String, dynamic>)['until'] as int;
    List<Reminder> plan(Duration lead) => planClasses(
          l10n: zh,
          days: [
            ScheduleDay(day: DateTime(2026, 11, 30), events: [_event('并行计算01', _at(30, 14), _at(30, 15, 30))]),
          ],
          courseNames: const {},
          lead: lead,
          now: now,
        );
    final r = plan(const Duration(minutes: 10)).single;
    expect(until(r), _at(30, 14).millisecondsSinceEpoch);
    expect(ReminderTarget.decode(r.payload), isA<OpenTimetable>());
    // 上课那一刻才响的、推到下课才响的，不能一响就作废。
    expect(until(plan(Duration.zero).single), _at(30, 14, 5).millisecondsSinceEpoch);
    expect(until(r.movedTo(_at(30, 15))), _at(30, 15, 5).millisecondsSinceEpoch);
    // 余额这类晚了也照样弹。
    final balance = balanceReminder(zh, cents: 1240, below: 2000, now: now);
    expect(balance.payload, const OpenCard().encode());
  });

  test('考前一晚的提醒写着「明天」，过了零点作废', () {
    final plan = planExams(
      l10n: zh,
      exams: [
        const Exam(
          course: '数值分析',
          time: '2026-12-25 08:30-10:30',
          session: '',
          weekday: 5,
          room: null,
          seat: null,
          className: null,
          conflict: false,
        ),
      ],
      lead: const Duration(hours: 1),
      now: now,
    );
    expect([for (final r in plan) r.until], [DateTime(2026, 12, 25), DateTime(2026, 12, 25, 8, 30)]);
  });

  test('越过阈值：低了提醒一次，回到阈值（含）以上之前不再提醒', () {
    ({bool notify, bool alerted}) step(num value, {bool alerted = false, bool enabled = true, num? threshold = 20}) =>
        thresholdStep(enabled: enabled, alerted: alerted, value: value, threshold: threshold);

    expect(step(12), (notify: true, alerted: false));
    expect(step(12, alerted: true), (notify: false, alerted: true));
    expect(step(20, alerted: true), (notify: false, alerted: false));
    expect(step(30, alerted: true), (notify: false, alerted: false));
    // 开关关着：不发，但回升照样记下。
    expect(step(12, enabled: false), (notify: false, alerted: false));
    expect(step(25, enabled: false, alerted: true), (notify: false, alerted: false));
    // 磁贴上关了提醒。
    expect(step(1, threshold: null, alerted: true), (notify: false, alerted: false));
  });

  group('阈值跟着磁贴', () {
    TileSlot slot(String key, String member) =>
        TileSlot(key: key, members: [member], rect: GridRect(key, 0, 0, 2, 2));

    test('没放磁贴用磁贴的默认值', () {
      expect(balanceThreshold(const [], const {}), 2000);
      expect(powerThreshold(const [], const {}), 10);
    });

    test('放了两块取较高的；选了关闭提醒的那块不算', () {
      final slots = [slot('a', 'balance'), slot('b', 'balance'), slot('c', 'power')];
      expect(
        balanceThreshold(slots, {
          tileInstance('a', 'balance'): {'alertBelow': '1000'},
          tileInstance('b', 'balance'): {'alertBelow': '5000'},
        }),
        5000,
      );
      expect(
        balanceThreshold(slots, {
          tileInstance('a', 'balance'): {'alertBelow': 'off'},
          tileInstance('b', 'balance'): {'alertBelow': '1000'},
        }),
        1000,
      );
      // 没设过的那块按磁贴默认值算。
      expect(powerThreshold(slots, const {}), 10);
    });

    test('每一块都关了提醒，就不提醒', () {
      final slots = [slot('a', 'power')];
      expect(powerThreshold(slots, {tileInstance('a', 'power'): {'alertBelow': 'off'}}), isNull);
    });
  });

  group('排程器', () {
    test('取到预约：只撤这一类的旧提醒，再按新数据排', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      await scheduler.syncClasses([
        ScheduleDay(day: DateTime(2026, 11, 30), events: [
          _event('并行计算01', _at(30, 10), _at(30, 11, 50)),
        ]),
      ], const {});
      await scheduler.syncReservations([
        _reservation('a', DateTime(2026, 12, 1), 10),
        _reservation('b', DateTime(2026, 12, 2), 10),
      ]);
      expect(port.pending.length, 3);

      // 网页上取消了一条：再取到时只剩一条。
      await scheduler.syncReservations([_reservation('b', DateTime(2026, 12, 2), 10)]);
      final kinds = [for (final r in port.pending.values) r.kind];
      expect(kinds.where((k) => k == ReminderKind.reservations).length, 1);
      expect(kinds.where((k) => k == ReminderKind.classes).length, 1);
      expect(port.pending.values.firstWhere((r) => r.kind == ReminderKind.reservations).at,
          DateTime(2026, 12, 2, 9, 30));
    });

    test('上课期间不通知：落在课上的推到下课，改了设置按时刻的全部重排', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      await scheduler.setOn(ReminderKind.classes, false);
      // 12月1日 13:30–15:10 有课；14:00 的预约提前 30 分钟是 13:30——上课那一刻不算课上；
      // 15:00 的预约提前 30 分钟是 14:30，在课上，推到 15:10。
      await scheduler.syncClasses([
        ScheduleDay(day: DateTime(2026, 12, 1), events: [
          _event('并行计算01', DateTime(2026, 12, 1, 13, 30), DateTime(2026, 12, 1, 15, 10)),
        ]),
      ], const {});
      await scheduler.syncReservations([
        _reservation('a', DateTime(2026, 12, 1), 14),
        _reservation('b', DateTime(2026, 12, 1), 15),
      ]);
      expect([for (final r in port.pending.values) r.at]..sort(),
          [DateTime(2026, 12, 1, 13, 30), DateTime(2026, 12, 1, 15, 10)]);

      await scheduler.setQuietInClass(false);
      expect([for (final r in port.pending.values) r.at]..sort(),
          [DateTime(2026, 12, 1, 13, 30), DateTime(2026, 12, 1, 14, 30)]);
    });

    test('上课期间不通知：立即发的此刻在上课就排到下课；关掉那一类连同撤掉', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      await scheduler.syncClasses([
        ScheduleDay(day: now, events: [
          _event('并行计算01', now.subtract(const Duration(minutes: 20)), now.add(const Duration(minutes: 30))),
        ]),
      ], const {});
      await scheduler.checkPower(6, 10);
      expect(port.shown, isEmpty);
      final deferred = port.pending.values.where((r) => r.kind == ReminderKind.power).single;
      expect(deferred.at, now.add(const Duration(minutes: 30)));

      await scheduler.setOn(ReminderKind.power, false);
      expect(port.pending.values.where((r) => r.kind == ReminderKind.power), isEmpty);
    });

    test('挨着的两次取数不交错：最后剩下的是后一次的', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      final first = scheduler.syncReservations([
        _reservation('a', DateTime(2026, 12, 1), 10),
        _reservation('b', DateTime(2026, 12, 2), 10),
        _reservation('c', DateTime(2026, 12, 3), 10),
      ]);
      final second = scheduler.syncReservations([_reservation('c', DateTime(2026, 12, 3), 10)]);
      await Future.wait([first, second]);
      expect([for (final r in port.pending.values) r.at], [DateTime(2026, 12, 3, 9, 30)]);
    });

    test('关掉一类就撤掉它；改提前量按最近的数据重排', () async {
      final port = FakeNotifications();
      final prefs = MemoryPrefs();
      final scheduler = _scheduler(port, prefs);
      await scheduler.syncActivities([_activity(7, DateTime(2026, 12, 1, 19))]);
      expect(port.pending.values.single.at, DateTime(2026, 12, 1, 18));

      await scheduler.setLead(ReminderKind.activities, const Duration(hours: 2));
      expect(port.pending.values.single.at, DateTime(2026, 12, 1, 17));
      expect(port.pending.values.single.body, startsWith('2 小时后开始'));
      expect(prefs.values[ReminderKeys.lead(ReminderKind.activities)], 120);

      await scheduler.setOn(ReminderKind.activities, false);
      expect(port.pending, isEmpty);
      // 关着时再取到也不排。
      await scheduler.syncActivities([_activity(7, DateTime(2026, 12, 1, 19))]);
      expect(port.pending, isEmpty);

      await scheduler.setOn(ReminderKind.activities, true);
      expect(port.pending.values.single.at, DateTime(2026, 12, 1, 17));
    });

    test('余额默认不提醒；电量低于阈值发一次，回升后再低再发', () async {
      final port = FakeNotifications();
      final prefs = MemoryPrefs();
      final scheduler = _scheduler(port, prefs);

      await scheduler.checkBalance(1240, 2000);
      expect(port.shown, isEmpty);

      await scheduler.checkPower(7.5, 10);
      await scheduler.checkPower(6, 10);
      expect(port.shown.length, 1);
      expect(port.shown.single.title, '电量 7.5 kWh');
      expect(port.shown.single.body, '低于 10 kWh');
      expect(port.shown.single.target, isA<OpenElectricity>());

      await scheduler.checkPower(30, 10);
      await scheduler.checkPower(8, 10);
      expect(port.shown.length, 2);
    });

    test('打开余额提醒后：「余额 ¥12.40」「低于 ¥20.00」', () async {
      final port = FakeNotifications();
      final scheduler = _scheduler(port, MemoryPrefs());
      await scheduler.setOn(ReminderKind.balance, true);
      await scheduler.checkBalance(1240, 2000);
      expect(port.shown.single.title, '余额 ¥12.40');
      expect(port.shown.single.body, '低于 ¥20.00');
    });

    test('没有通知权限时发不出去，不算提醒过：有了权限、下次还低照样提醒', () async {
      final port = FakeNotifications()..allowed = false;
      final prefs = MemoryPrefs();
      final scheduler = _scheduler(port, prefs);
      await scheduler.checkPower(5, 10);
      expect(port.shown, isEmpty);
      expect(prefs.values[ReminderKeys.alerted(ReminderKind.power)], isNull);

      port.allowed = true;
      await scheduler.checkPower(5, 10);
      expect(port.shown.length, 1);
    });

    test('换身份：撤掉全部提醒、清掉阈值记录，开关与提前量留着', () async {
      final port = FakeNotifications();
      final prefs = MemoryPrefs();
      final scheduler = _scheduler(port, prefs);
      await scheduler.setLead(ReminderKind.reservations, const Duration(hours: 1));
      await scheduler.syncReservations([_reservation('a', DateTime(2026, 12, 1), 10)]);
      await scheduler.checkPower(5, 10);
      expect(prefs.values[ReminderKeys.alerted(ReminderKind.power)], isTrue);

      await scheduler.forgetIdentity();
      expect(port.pending, isEmpty);
      expect(prefs.values[ReminderKeys.alerted(ReminderKind.power)], isNull);
      expect(prefs.values[ReminderKeys.lead(ReminderKind.reservations)], 60);

      // 上一个人的数据不再拿来重排。
      await scheduler.setLead(ReminderKind.reservations, const Duration(minutes: 30));
      expect(port.pending, isEmpty);
    });

    test('这次启动还没取到数据时改提前量：已排的留着，等取到再重排', () async {
      final port = FakeNotifications();
      // 上次启动排下的那条。
      final old = planActivities(
              l10n: zh, joined: [_activity(7, DateTime(2026, 12, 1, 19))], lead: const Duration(hours: 1), now: now)
          .single;
      port.pending[old.id] = old;
      final scheduler = _scheduler(port, MemoryPrefs());

      await scheduler.setLead(ReminderKind.activities, const Duration(hours: 2));
      expect(port.pending.values.single.at, DateTime(2026, 12, 1, 18));

      await scheduler.syncActivities([_activity(7, DateTime(2026, 12, 1, 19))]);
      expect(port.pending.values.single.at, DateTime(2026, 12, 1, 17));

      // 关掉则不论有没有数据都撤。
      port.pending[old.id] = old;
      final fresh = _scheduler(port, MemoryPrefs());
      await fresh.setOn(ReminderKind.activities, false);
      expect(port.pending, isEmpty);
    });

    test('取到日程且还没问过通知权限时，请外壳弹面板问一次', () async {
      final prefs = MemoryPrefs();
      final scheduler = _scheduler(FakeNotifications(), prefs);
      await scheduler.syncClasses(const [], const {});
      expect(scheduler.permissionPromptDue.value, isTrue);

      final asked = _scheduler(FakeNotifications(), MemoryPrefs({ReminderKeys.permissionAsked: true}));
      await asked.syncClasses(const [], const {});
      expect(asked.permissionPromptDue.value, isFalse);
    });
  });

  test('别处取到预约、余额时，旁观者交给排程器', () async {
    final port = FakeNotifications();
    final prefs = MemoryPrefs();
    final scheduler = _scheduler(port, prefs);
    await scheduler.setOn(ReminderKind.balance, true);
    final container = ProviderContainer(
      observers: [ReminderObserver(scheduler, classesChanged: (_) async {})],
      retry: (_, _) => null,
      overrides: [
        reminderSchedulerProvider.overrideWithValue(scheduler),
        preferencesProvider.overrideWithValue(prefs),
        bookingRepositoryProvider.overrideWithValue(_Booking({
          campusSite: [_reservation('a', DateTime(2026, 12, 1), 10)],
        })),
        smartcardRepositoryProvider.overrideWithValue(_Card(1240)),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(myReservationsProvider, (_, _) {});
    addTearDown(sub.close);
    await container.read(myReservationsProvider.future);
    await container.read(cardAccountProvider.future);
    // 旁观者把排程挪到下一个微任务里做。
    await pumpEventQueue();

    expect([for (final r in port.pending.values) r.at], [DateTime(2026, 12, 1, 9, 30)]);
    expect(port.shown.single.title, '余额 ¥12.40');
  });
}
