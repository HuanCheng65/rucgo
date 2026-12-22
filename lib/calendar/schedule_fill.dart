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
  if (timetable == null) return days;
  final byDay = _planned(days, timetable, termNotes);
  if (byDay.isEmpty) return days;

  return [
    for (final day in days)
      if (byDay[day.day] case final meetings?)
        _fill(day, meetings, timetable)
      else
        day,
  ];
}

/// 插件把课表从 [school] 改成了 [now]：门户日程里的课照着改。
///
/// 只动两份课表不一样的那几次课：不上了的从日程里去掉，新排的加上，换了教室、时间的
/// 是去掉一次再加一次。别的一律不动，门户自己调过的课也留着。
List<ScheduleDay> followTimetable(
  List<ScheduleDay> days, {
  required Timetable school,
  required Timetable now,
  CalendarNotes? termNotes,
}) {
  if (identical(school, now)) return days;
  final before = _planned(days, school, termNotes);
  final after = _planned(days, now, termNotes);
  Map<String, ScheduleEvent> events(List<DatedMeeting>? meetings, Timetable timetable) {
    final all = [for (final m in meetings ?? const <DatedMeeting>[]) ?_eventOf(m, timetable)];
    return {
      for (final e in all) [e.title, e.location, e.note, e.from, e.to].join('\u0000'): e,
    };
  }

  return [
    for (final day in days)
      () {
        final was = events(before[day.day], school);
        final want = events(after[day.day], now);
        final gone = [for (final e in was.entries) if (!want.containsKey(e.key)) e.value];
        final added = [for (final e in want.entries) if (!was.containsKey(e.key)) e.value];
        if (gone.isEmpty && added.isEmpty) return day;
        final names = {
          for (final m in before[day.day] ?? const <DatedMeeting>[])
            school.courseOf(m.meeting).className: school.courseOf(m.meeting).courseName,
        };
        bool dropped(ScheduleEvent e) =>
            e.categoryId == scheduleCourseCategory &&
            !e.allDay &&
            gone.any((g) =>
                (e.title == g.title || e.title == names[g.title]) && e.from.isBefore(g.to) && e.to.isAfter(g.from));
        return _sorted(day.day, [for (final e in day.events) if (!dropped(e)) e, ...added]);
      }(),
  ];
}

/// 照课表与校历，[days] 这几天各有哪几次课。校历里有读不懂的调课说法的那天不在里面；
/// 课表推不出日期、校历读不懂时是空的。
Map<DateTime, List<DatedMeeting>> _planned(List<ScheduleDay> days, Timetable timetable, CalendarNotes? termNotes) {
  final monday = timetable.firstMonday;
  if (days.isEmpty || monday == null) return const {};
  final sorted = [...days]..sort((a, b) => a.day.compareTo(b.day));
  final from = sorted.first.day;
  final to = sorted.last.day;
  try {
    final adjustments = termNotes == null
        ? readAdjustments(CalendarNotes.from(days), from: from, to: to)
        : readAdjustments(termNotes.updatedWith(days), from: monday, to: timetable.lastSunday(monday));
    final unsure = {for (final u in adjustments.unreadable) u.day};
    final byDay = <DateTime, List<DatedMeeting>>{};
    for (final m in expandMeetings(timetable, adjustments, from: from, to: to)) {
      if (!unsure.contains(m.day)) (byDay[m.day] ??= []).add(m);
    }
    return byDay;
  } on Object catch (error) {
    log('用课表补日程失败，原样显示门户日程', name: 'schedule', error: error);
    return const {};
  }
}

/// 一次课写成日程。读不出时刻的是 null。
ScheduleEvent? _eventOf(DatedMeeting m, Timetable timetable) {
  final (:day, :meeting, follows: _) = m;
  final CourseTask course;
  final Duration start, end;
  try {
    course = timetable.courseOf(meeting);
    (start, end) = meetingClock(timetable, meeting);
  } on FormatException {
    return null;
  }
  return ScheduleEvent(
    title: course.className,
    location: meeting.room,
    // 与门户同步过来的课同一种写法，卡片从这里读节次。
    note: '课程:${course.className};上课时间：星期${meeting.weekday} '
        '第${meeting.fromPeriod}～${meeting.toPeriod}节;老师:${course.teachers}',
    category: '课表',
    categoryId: scheduleCourseCategory,
    from: DateTime(day.year, day.month, day.day).add(start),
    to: DateTime(day.year, day.month, day.day).add(end),
  );
}

ScheduleDay _sorted(DateTime day, List<ScheduleEvent> events) => ScheduleDay(
      day: day,
      events: events..sort((a, b) => a.allDay != b.allDay ? (a.allDay ? -1 : 1) : a.from.compareTo(b.from)),
    );

ScheduleDay _fill(ScheduleDay day, List<DatedMeeting> meetings, Timetable timetable) {
  final courses = [for (final e in day.events) if (e.categoryId == scheduleCourseCategory && !e.allDay) e];
  final added = <ScheduleEvent>[];
  for (final m in meetings) {
    final event = _eventOf(m, timetable);
    if (event == null) continue;
    final courseName = timetable.courseOf(m.meeting).courseName;
    final known = courses.any((e) =>
        e.title == event.title ||
        e.title == courseName ||
        (e.from.isBefore(event.to) && e.to.isAfter(event.from)));
    if (!known) added.add(event);
  }
  return added.isEmpty ? day : _sorted(day.day, [...day.events, ...added]);
}
