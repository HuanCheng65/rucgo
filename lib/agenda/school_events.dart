/// 门户日程（已补课，见 `calendar/schedule_fill.dart`）换成统一模型里的日程。
library;

import '../systems/portal/schedule.dart';
import 'agenda.dart';

/// 课、校历与个人日程，按 [days] 的次序。[courseNames] 是班级名 → 课程名，查不到就用
/// 班级名。
List<AgendaEvent> schoolEvents(Iterable<ScheduleDay> days, {Map<String, String> courseNames = const {}}) => [
      for (final day in days)
        for (final e in day.events) _event(e, courseNames),
    ];

AgendaEvent _event(ScheduleEvent e, Map<String, String> courseNames) {
  final source = switch (e.categoryId) {
    ScheduleEvent.courseCategory => AgendaSource.courses,
    CalendarNotes.category => AgendaSource.calendar,
    _ => AgendaSource.personal,
  };
  final isCourse = source == AgendaSource.courses;
  return AgendaEvent(
    // 门户不给编号。同一个班级、同一刻开始的只会是同一节；教室改了编号不变。
    id: '$source:${e.title}:${e.from.toIso8601String()}',
    title: isCourse ? courseNames[e.title] ?? e.title : e.title,
    source: source,
    course: isCourse ? e.title : null,
    place: e.location.isEmpty ? null : e.location,
    start: e.from,
    end: e.to,
    allDay: e.allDay,
  );
}
