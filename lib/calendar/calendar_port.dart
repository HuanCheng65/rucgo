/// 系统日历的那几样操作。同步逻辑只认这个接口，测试里换成内存里的假日历。
library;

import 'package:device_calendar_plus/device_calendar_plus.dart';

import 'calendar_plan.dart';

enum CalendarAccess { granted, denied, notAsked }

abstract interface class CalendarPort {
  /// 此刻有没有读写日历的权限。不弹窗。
  Future<CalendarAccess> access();

  /// 弹系统的授权框，返回结果。
  Future<CalendarAccess> request();

  /// 打开本应用的系统设置页，去那里开权限。
  Future<void> openSettings();

  /// 可写的日历里，编号是 [id] 或名字在 [names] 里的那一个。都没有是 null。
  Future<String?> findCalendar({String? id, required Set<String> names});

  /// 在本机账户下新建一个日历，返回编号。
  Future<String> createCalendar(String name);

  Future<void> deleteCalendar(String id);

  /// [calendarId] 里全部日程的编号。
  Future<Set<String>> eventIds(String calendarId);

  Future<String> createEvent(String calendarId, PlannedEvent event);

  Future<void> updateEvent(String eventId, PlannedEvent event);

  Future<void> deleteEvent(String eventId);
}

/// 接 device_calendar_plus。
class DeviceCalendarPort implements CalendarPort {
  DeviceCalendarPort([DeviceCalendar? plugin]) : _plugin = plugin ?? DeviceCalendar.instance;

  final DeviceCalendar _plugin;

  /// 日历的颜色：人大红（`tokens.dart` 的 brand）。系统日历只收 #RRGGBB。
  static const _color = '#8C1D24';

  static CalendarAccess _of(CalendarPermissionStatus status) => switch (status) {
        CalendarPermissionStatus.granted => CalendarAccess.granted,
        CalendarPermissionStatus.notDetermined => CalendarAccess.notAsked,
        // 只给了「仅添加」不够：差量同步要读出已有的日程、改、删。
        CalendarPermissionStatus.writeOnly ||
        CalendarPermissionStatus.denied ||
        CalendarPermissionStatus.restricted =>
          CalendarAccess.denied,
      };

  @override
  Future<CalendarAccess> access() async => _of(await _plugin.hasPermissions());

  @override
  Future<CalendarAccess> request() async => _of(await _plugin.requestPermissions());

  @override
  Future<void> openSettings() => _plugin.openAppSettings();

  @override
  Future<String?> findCalendar({String? id, required Set<String> names}) async {
    final calendars = [for (final c in await _plugin.listCalendars()) if (!c.readOnly) c];
    return (calendars.where((c) => c.id == id).firstOrNull ??
            calendars.where((c) => names.contains(c.name)).firstOrNull)
        ?.id;
  }

  @override
  Future<String> createCalendar(String name) => _plugin.createCalendar(name: name, colorHex: _color);

  @override
  Future<void> deleteCalendar(String id) => _plugin.deleteCalendar(id);

  /// 日程只会落在学期前后，取前后各三年足够把这个日历里的全部列出来。
  @override
  Future<Set<String>> eventIds(String calendarId) async {
    final now = DateTime.now();
    final events = await _plugin.listEvents(
      DateTime(now.year - 3),
      DateTime(now.year + 3),
      calendarIds: [calendarId],
    );
    return {for (final e in events) e.instanceId};
  }

  @override
  Future<String> createEvent(String calendarId, PlannedEvent event) => _plugin.createEvent(
        calendarId: calendarId,
        title: event.title,
        startDate: event.start,
        endDate: event.end,
        isAllDay: event.allDay,
        description: event.notes,
        location: event.location,
        timeZone: calendarTimeZone,
      );

  @override
  Future<void> updateEvent(String eventId, PlannedEvent event) => _plugin.updateEvent(
        instanceId: eventId,
        title: event.title,
        startDate: event.start,
        endDate: event.end,
        isAllDay: event.allDay,
        description: Patch.set(event.notes),
        location: switch (event.location) {
          null => const Patch.clear(),
          final location => Patch.set(location),
        },
        timeZone: calendarTimeZone,
      );

  @override
  Future<void> deleteEvent(String eventId) => _plugin.deleteEvent(instanceId: eventId);
}
