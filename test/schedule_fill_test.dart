import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/calendar/schedule_fill.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/jw_timetable.dart';

/// 本科教务课表的真回包（2025-2026 秋季学期）：并行计算01班 星期二第 9–10 节，
/// 1–4、6–16 周；第一周从 2025-09-08 开始。
Timetable _timetable() {
  final f = asJsonObject(File('test/fixtures/undergraduate_timetable.json').readAsStringSync());
  final (monday, weeks) = parseJwCalendar(f['calendar']);
  return buildJwTimetable(
    const Term(code: '2025-2026-1', name: '2025-2026学年秋季学期'),
    arrangements: f['list'],
    unscheduled: f['nokb'],
    periods: parseJwPeriods(f['modes']),
    firstMonday: monday,
    weekCount: weeks,
  );
}

ScheduleEvent _event(String title, DateTime from, DateTime to, {int category = scheduleCourseCategory}) =>
    ScheduleEvent(
      title: title,
      location: '',
      note: '',
      category: category == scheduleCourseCategory ? '课表' : '校历',
      categoryId: category,
      from: from,
      to: to,
    );

final _tuesday = DateTime(2025, 9, 9);

void main() {
  test('门户日程漏了的课从课表补上，节次与时刻照课表', () {
    final days = fillFromTimetable([ScheduleDay(day: _tuesday, events: const [])], _timetable());
    final added = days.single.events.single;
    expect(added.title, '并行计算01班');
    expect(added.from, DateTime(2025, 9, 9, 16));
    expect(added.to, DateTime(2025, 9, 9, 17, 30));
    expect(added.location, '教一1302');
    expect(added.note, contains('第9～10节'));
    expect(added.categoryId, scheduleCourseCategory);
  });

  test('门户里已经有的不再补：同一个班级，或者时间重叠的课', () {
    final same = _event('并行计算01班', DateTime(2025, 9, 9, 16), DateTime(2025, 9, 9, 17, 30));
    expect(fillFromTimetable([ScheduleDay(day: _tuesday, events: [same])], _timetable()).single.events,
        [same]);

    // 门户写的是别的名字，时间撞上了，也当它是同一节。
    final renamed = _event('并行计算', DateTime(2025, 9, 9, 16), DateTime(2025, 9, 9, 17, 30));
    expect(fillFromTimetable([ScheduleDay(day: _tuesday, events: [renamed])], _timetable()).single.events,
        [renamed]);
  });

  test('校历上放假的那天不补', () {
    final holiday = _event('国庆节放假', DateTime(2025, 9, 9), DateTime(2025, 9, 9, 23, 59), category: CalendarNotes.category);
    final days = fillFromTimetable([ScheduleDay(day: _tuesday, events: [holiday])], _timetable());
    expect(days.single.events, [holiday]);
  });

  test('不在上课周的不补；没有课表原样返回', () {
    // 第 5 周（2025-10-07）这门课停一次。
    final week5 = DateTime(2025, 10, 7);
    expect(fillFromTimetable([ScheduleDay(day: week5, events: const [])], _timetable()).single.events, isEmpty);
    final days = [ScheduleDay(day: _tuesday, events: const [])];
    expect(fillFromTimetable(days, null), same(days));
  });

  test('调课日只取到那一天，放假那天不在里面，也照整学期的校历认对', () {
    // 9月16日（星期二）放假，9月20日（星期六）补星期二的课。
    final makeup = _event('上星期二的课', DateTime(2025, 9, 20), DateTime(2025, 9, 20, 23, 59),
        category: CalendarNotes.category);
    final notes = CalendarNotes({
      DateTime(2025, 9, 16): ['放假'],
    });
    final day = fillFromTimetable([ScheduleDay(day: DateTime(2025, 9, 20), events: [makeup])], _timetable(),
            termNotes: notes)
        .single;
    expect(day.events.map((e) => e.title), ['上星期二的课', '并行计算01班']);

    // 存着的校历说这天放假，新取到的没有了：以新的为准。
    final stale = CalendarNotes({_tuesday: const ['放假']});
    expect(
        fillFromTimetable([ScheduleDay(day: _tuesday, events: const [])], _timetable(), termNotes: stale)
            .single
            .events
            .single
            .title,
        '并行计算01班');
  });
}
