import 'package:rucgo/calendar/calendar_plan.dart';
import 'package:rucgo/calendar/calendar_port.dart';

/// 日历的替身：一个日历、里面的日程按编号存。
class FakeCalendar implements CalendarPort {
  CalendarAccess granted = CalendarAccess.granted;
  final calendars = <String, String>{}; // 编号 → 名字
  final events = <String, ({String calendar, PlannedEvent event})>{};
  int _next = 0;
  int writes = 0;

  /// 第几次 createEvent 时抛错，模拟写到一半失败。
  int? failOnCreate;

  @override
  Future<CalendarAccess> access() async => granted;

  @override
  Future<CalendarAccess> request() async => granted;

  @override
  Future<void> openSettings() async {}

  @override
  Future<String?> findCalendar({String? id, required Set<String> names}) async =>
      calendars.containsKey(id)
          ? id
          : calendars.entries.where((e) => names.contains(e.value)).firstOrNull?.key;

  @override
  Future<String> createCalendar(String name) async {
    final id = 'cal${_next++}';
    calendars[id] = name;
    return id;
  }

  @override
  Future<void> deleteCalendar(String id) async {
    calendars.remove(id);
    events.removeWhere((_, e) => e.calendar == id);
  }

  @override
  Future<Set<String>> eventIds(String calendarId) async =>
      {for (final e in events.entries) if (e.value.calendar == calendarId) e.key};

  @override
  Future<String> createEvent(String calendarId, PlannedEvent event) async {
    writes++;
    if (failOnCreate case final n? when writes == n) throw StateError('写到一半失败');
    final id = 'ev${_next++}';
    events[id] = (calendar: calendarId, event: event);
    return id;
  }

  @override
  Future<void> updateEvent(String eventId, PlannedEvent event) async {
    writes++;
    events[eventId] = (calendar: events[eventId]!.calendar, event: event);
  }

  @override
  Future<void> deleteEvent(String eventId) async {
    writes++;
    if (events.remove(eventId) == null) throw StateError('没有 $eventId');
  }

  List<PlannedEvent> get all => [for (final e in events.values) e.event]..sort((a, b) => a.key.compareTo(b.key));
}
