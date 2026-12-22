/// 用课表把门户日程里漏掉的课补上。
library;

import 'dart:developer' show log;

import '../systems/graduate/timetable.dart';
import '../systems/portal/schedule.dart';
import 'calendar_plan.dart';

/// 门户日程里课表那一类的分类标识，见 [ScheduleEvent.categoryId]。
const scheduleCourseCategory = ScheduleEvent.courseCategory;

/// 把 [timetable] 在 [days] 这几天里的课，门户日程没有的那些补进去。
///
/// [termNotes] 是整学期的校历（可以是存着的旧的，[days] 里有的日子以 [days] 为准）。
/// 「上星期二的课」指哪个星期二要看附近哪天放假，只看 [days] 这几天，放假那天不在
/// 里面时会认错。
///
/// 「今天」页的日程卡片以门户日程为准：调课只在那里看得见。可门户的课是教务同步
/// 过去的，会漏——2026-12-01 内测同学今晚有课，日程里却没有，卡片在下午五点多就
/// 说「今天的安排已结束」。说没课比多列一节更误事，所以漏了的从课表补。
///
/// - **门户里有的一律不动。**同一天里同一个班级（标题就是班级名），或者时间重叠
///   的一条课表类日程，就算门户已经有了，不再补。
/// - **调课、放假照校历算**，与写进系统日历的那份同一套规则（[expandMeetings]）。
///   校历里有读不懂的调课说法的那天不补：不知道那天该上哪天的课。
/// - 课表推不出日期、校历读不懂，就原样返回，不补也不报错：补课只是兜底，不能让
///   日程本身因为它显示不出来。
List<ScheduleDay> fillFromTimetable(List<ScheduleDay> days, Timetable? timetable, {CalendarNotes? termNotes}) {
  final monday = timetable?.firstMonday;
  if (timetable == null || days.isEmpty || monday == null) return days;
  final sorted = [...days]..sort((a, b) => a.day.compareTo(b.day));
  final from = sorted.first.day;
  final to = sorted.last.day;

  final List<DatedMeeting> planned;
  final Set<DateTime> unsure;
  try {
    final adjustments = termNotes == null
        ? readAdjustments(CalendarNotes.from(days), from: from, to: to)
        : readAdjustments(termNotes.updatedWith(days), from: monday, to: timetable.lastSunday(monday));
    unsure = {for (final u in adjustments.unreadable) u.day};
    planned = expandMeetings(timetable, adjustments, from: from, to: to);
  } on Object catch (error) {
    log('用课表补日程失败，原样显示门户日程', name: 'schedule', error: error);
    return days;
  }

  final byDay = <DateTime, List<DatedMeeting>>{};
  for (final m in planned) {
    if (!unsure.contains(m.day)) (byDay[m.day] ??= []).add(m);
  }
  if (byDay.isEmpty) return days;

  return [
    for (final day in days)
      if (byDay[day.day] case final meetings?)
        _fill(day, meetings, timetable)
      else
        day,
  ];
}

ScheduleDay _fill(ScheduleDay day, List<DatedMeeting> meetings, Timetable timetable) {
  final courses = [for (final e in day.events) if (e.categoryId == scheduleCourseCategory && !e.allDay) e];
  final added = <ScheduleEvent>[];
  for (final (:day, :meeting, follows: _) in meetings) {
    final CourseTask course;
    final Duration start, end;
    try {
      course = timetable.courseOf(meeting);
      (start, end) = meetingClock(timetable, meeting);
    } on FormatException {
      continue;
    }
    final from = DateTime(day.year, day.month, day.day).add(start);
    final to = DateTime(day.year, day.month, day.day).add(end);
    final known = courses.any((e) =>
        e.title == course.className ||
        e.title == course.courseName ||
        (e.from.isBefore(to) && e.to.isAfter(from)));
    if (known) continue;
    added.add(ScheduleEvent(
      title: course.className,
      location: meeting.room,
      // 与门户同步过来的课同一种写法，卡片从这里读节次。
      note: '课程:${course.className};上课时间：星期${meeting.weekday} '
          '第${meeting.fromPeriod}～${meeting.toPeriod}节;老师:${course.teachers}',
      category: '课表',
      categoryId: scheduleCourseCategory,
      from: from,
      to: to,
    ));
  }
  if (added.isEmpty) return day;
  final events = [...day.events, ...added]
    ..sort((a, b) => a.allDay != b.allDay ? (a.allDay ? -1 : 1) : a.from.compareTo(b.from));
  return ScheduleDay(day: day.day, events: events);
}
