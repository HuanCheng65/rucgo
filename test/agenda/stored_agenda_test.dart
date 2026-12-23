import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/calendar/calendar_plan.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_observer.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/plugins/calendar_services.dart' show calendarEventList;
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/calendar_sync.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/widgets/widget_snapshot.dart';

import '../support/calendar.dart';
import '../support/reminders.dart';
import '../support/settings.dart';

final _l10n = lookupL10n(const Locale('zh'));

/// 2026-11-30 星期一 09:30。
final _now = DateTime(2026, 11, 30, 9, 30);

AgendaTodo _todo(String title, TodoDue? due, {DateTime? doneAt}) =>
    AgendaTodo(id: title, title: title, source: AgendaSource.personal, due: due, doneAt: doneAt);

AgendaEvent _event(String title, DateTime start, DateTime end, {String? place, bool allDay = false}) => AgendaEvent(
      id: title,
      title: title,
      source: AgendaSource.personal,
      kind: EventKind.other,
      start: start,
      end: end,
      place: place,
      allDay: allDay,
    );

List<Reminder> _todos(List<AgendaTodo> todos, {Duration lead = const Duration(hours: 3)}) =>
    planTodos(l10n: _l10n, todos: todos, lead: lead, now: _now);

class _Rename extends Plugin {
  @override
  String get id => 'test.rename';

  @override
  Trust get trust => Trust.user;

  @override
  Grants get grants => const Grants(intercept: {'calendar.events@1'});

  @override
  void setup(PluginScope scope) => scope.intercept(
    calendarEventList,
    (batch, next) async => [
      for (final e in await next(batch))
        PlannedEvent(
          key: e.key,
          title: '【日程】${e.title}',
          location: e.location,
          notes: e.notes,
          start: e.start,
          end: e.end,
          allDay: e.allDay,
        ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDateFormatting);

  test('编号段：各类互不相交，也不碰登录通知与迷你应用的', () {
    for (final kind in ReminderKind.values) {
      expect(kind.owns(signInNoticeId), isFalse);
      expect(kind.owns(1000000), isFalse);
      expect([for (final k in ReminderKind.values) if (k.owns(kind.idBase)) k], [kind]);
    }
  });

  group('日程开始前', () {
    test('有时刻的按提前量，全天的当天早上，过了的不排', () {
      final planned = planEvents(
        l10n: _l10n,
        events: [
          _event('晨会', DateTime(2026, 11, 30, 9), DateTime(2026, 11, 30, 10)),
          _event('组会', DateTime(2026, 11, 30, 15), DateTime(2026, 11, 30, 16), place: '明德主楼 0302'),
          _event('开题', DateTime(2026, 12, 2), DateTime(2026, 12, 3), allDay: true),
        ],
        lead: const Duration(minutes: 15),
        now: _now,
      );
      expect([for (final r in planned) (r.at, r.title, r.body)], [
        (DateTime(2026, 11, 30, 14, 45), '15:00 组会', '15 分钟后开始 · 明德主楼 0302'),
        (DateTime(2026, 12, 2, 8), '开题', '今天'),
      ]);
    });
  });

  group('待办截止前', () {
    test('有时刻的按提前量；没有截止的、做完的不排', () {
      final planned = _todos([
        _todo('交报告', TodoDue.at(DateTime(2026, 11, 30, 22))),
        _todo('买书', null),
        _todo('打卡', TodoDue.at(DateTime(2026, 11, 30, 23)), doneAt: _now),
      ]);
      expect((planned.single.at, planned.single.title, planned.single.body),
          (DateTime(2026, 11, 30, 19), '交报告', '今天 22:00 截止'));
    });

    test('会落在半夜的挪到前一晚，写明天', () {
      final planned = _todos([_todo('第三章习题', TodoDue.at(DateTime(2026, 12, 2, 8)))]);
      expect((planned.single.at, planned.single.body), (DateTime(2026, 12, 1, 20), '明天 08:00 截止'));
    });

    test('只说了哪一天的当天早上；提前一天就再早一天', () {
      final todo = _todo('报名', TodoDue.day(DateTime(2026, 12, 3)));
      expect((_todos([todo]).single.at, _todos([todo]).single.body), (DateTime(2026, 12, 3, 9), '今天截止'));
      final early = _todos([todo], lead: const Duration(days: 1)).single;
      expect((early.at, early.body), (DateTime(2026, 12, 2, 9), '明天截止'));
    });

    test('同一刻的几件合成一条，最晚的截止过了才作废', () {
      final planned = _todos([
        _todo('报名', TodoDue.day(DateTime(2026, 12, 3))),
        _todo('缴费', TodoDue.day(DateTime(2026, 12, 3))),
      ]);
      expect((planned.single.title, planned.single.body), ('2 项待办即将截止', '报名、缴费'));
      expect(planned.single.until, DateTime(2026, 12, 4));
    });
  });

  test('写进系统日历：时刻按北京时间，全天的只看日期；重复的一次一条', () {
    final series = PersonalEvent.repeating(
        series: AgendaBook().apply([
      AddEvent(
        SingleEvent(title: '跑步', start: DateTime(2026, 11, 30, 7), end: DateTime(2026, 11, 30, 8), allDay: false),
        repeat: WeeklyRepeat(start: DateTime(2026, 11, 30), weekdays: const {1}),
        until: DateTime(2026, 12, 14),
      ),
    ], now: _now, starts: (_) => const []).book.events.values.single.series!);
    final planned = planPersonal((from, to) => [
          ...series.between(from, to),
          _event('开题', DateTime(2026, 12, 2), DateTime(2026, 12, 3), allDay: true),
        ], dateOf(_now));
    expect([for (final e in planned) (e.title, e.allDay, e.start)], [
      ('跑步', false, DateTime.utc(2026, 11, 29, 23)),
      ('跑步', false, DateTime.utc(2026, 12, 6, 23)),
      ('跑步', false, DateTime.utc(2026, 12, 13, 23)),
      ('开题', true, DateTime(2026, 12, 2)),
    ]);
    expect({for (final e in planned) e.key}, hasLength(4));
  });

  test('改了本机的日程与待办：提醒、小组件、系统日历都跟着变，不联网', () async {
    final widgets = <String, Object?>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('home_widget'), (call) async {
      final args = call.arguments as Map;
      if (call.method == 'saveWidgetData') widgets[args['id'] as String] = args['data'];
      if (call.method == 'getWidgetData') return widgets[args['id'] as String];
      return true;
    });
    final port = FakeNotifications();
    final scheduler =
        ReminderScheduler(port: port, settings: ReminderSettings(MemoryPrefs()), locale: () => const Locale('zh'));
    final device = FakeCalendar();
    final engine = CalendarSync(port: device, prefs: MemoryPrefs());
    await engine.setOn(true);
    final container = ProviderContainer(
      retry: (_, _) => null,
      observers: [
        ReminderObserver(scheduler, classesChanged: (_) async {}),
        const WidgetSnapshotObserver(),
        const CalendarSyncObserver(),
      ],
      overrides: [
        settingsProvider.overrideWith(MemorySettings.new),
        reminderSchedulerProvider.overrideWithValue(scheduler),
        calendarEngineProvider.overrideWithValue(engine),
        storedTermProvider.overrideWith((ref) async => null),
      ],
    );
    addTearDown(container.dispose);
    await keepStoredAgenda(container);

    final tomorrow = addDays(dateOf(DateTime.now()), 1);
    DateTime at(int hour) => DateTime(tomorrow.year, tomorrow.month, tomorrow.day, hour);
    final added = await container.read(agendaBookProvider.notifier).change([
      AddEvent(SingleEvent(title: '组会', start: at(15), end: at(16), allDay: false)),
      AddTodo('交报告', due: TodoDue.at(at(22))),
    ], starts: (_) => const []);
    await pumpEventQueue();
    expect({for (final r in port.pending.values) r.title: r.at}, {
      '15:00 组会': at(15).subtract(const Duration(minutes: 15)),
      '交报告': at(19),
    });
    List<Object?> shown() => [
          for (final i in (jsonDecode(widgets[SnapshotKeys.events]! as String) as Map)['items'] as List)
            (i as Map)['title'],
        ];
    expect(shown(), ['组会']);
    expect([for (final e in device.events.values) e.event.title], ['组会']);

    // 应用改写进系统日历的样子：只有系统日历变，别处照旧；停用后改回来。
    final sync = container.read(calendarSyncProvider.notifier);
    final kernel = container.read(pluginKernelProvider);
    await kernel.install(_Rename());
    sync.agendaChanged(container.read(storedAgendaProvider).value!);
    await pumpEventQueue();
    expect([for (final e in device.events.values) e.event.title], ['【日程】组会']);
    expect(shown(), ['组会']);
    await kernel.uninstall('test.rename');
    sync.agendaChanged(container.read(storedAgendaProvider).value!);
    await pumpEventQueue();
    expect([for (final e in device.events.values) e.event.title], ['组会']);

    // 撤销添加：都撤掉。
    await container.read(agendaBookProvider.notifier).change(added.undo, starts: (_) => const []);
    await pumpEventQueue();
    expect(port.pending, isEmpty);
    expect(shown(), isEmpty);
    expect(device.events, isEmpty);
  });
}
