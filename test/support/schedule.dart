import 'package:flutter/material.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/agenda/school.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/timetable/course_sheet.dart';
import 'package:rucgo/ui/timetable/day_row.dart';
import 'package:rucgo/ui/timetable/schedule_plan.dart';

/// 只有课表与校历的一学期。
SchedulePlan planOf(
  Timetable timetable, {
  CalendarNotes notes = const CalendarNotes.empty(),
  Iterable<AgendaEvent> events = const [],
  Iterable<AgendaTodo> todos = const [],
  bool dated = true,
}) {
  final monday = timetable.firstMonday!;
  final tints = const CourseTints.empty()
      .reconcile([for (final c in timetable.courses) c.classCode], slotCount: CoursePalette.count);
  final classes = {for (final c in timetable.courses) courseId(c.className): c};
  int? tint(AgendaEvent e) => switch (classes[e.series]) {
    final c? => tints.of(c.classCode) % CoursePalette.count,
    null => null,
  };
  return SchedulePlan(
    firstMonday: monday,
    weeks: teachingWeeksOf(timetable, notes) + 4,
    teachingWeeks: teachingWeeksOf(timetable, notes),
    dated: dated,
    events: [
      for (final e in schoolEvents(timetableDays(timetable, notes, monday, timetable.lastSunday(monday)),
          courseNames: {for (final c in timetable.courses) c.className: c.courseName}))
        if (e.kind != EventKind.calendar) e,
      ...events,
    ],
    todos: todos,
    notesOn: notes.on,
    tintOf: (e) => switch (tint(e)) {
      final i? => RucColors.light.courses[i],
      null => null,
    },
    lessonOf: (e) => lessonOfEvent(e, timetable, classes[e.series], tint: tint(e)),
    onEvent: (_) {},
    onTodo: (_) {},
  );
}

/// 第 [week] 周的七天，[open] 时都展开。
Widget weekOf(SchedulePlan plan, int week, {bool open = false, DateTime? now}) => Column(
  children: [
    for (var i = 0; i < 7; i++)
      DayRow(
        day: addDays(plan.mondayOfWeek(week), i),
        plan: plan,
        now: now ?? plan.firstMonday,
        open: open ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation,
        onToggle: () {},
        onPick: (_) {},
        onAdd: (_, _) {},
      ),
  ],
);
