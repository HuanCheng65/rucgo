/// 课程的详情与清单，和一节课交给插件的样子。
library;

import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/sheet.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../systems/graduate/timetable.dart';
import '../agenda/agenda_format.dart';
import '../agenda/todos_about.dart';
import '../format.dart';

/// 交给插件的一节课。
LessonProps lessonProps(Meeting m, CourseTask course, {required int week, int? tint}) => LessonProps(
      name: course.courseName,
      room: m.room,
      teachers: course.teachers,
      weekday: m.weekday,
      fromPeriod: m.fromPeriod,
      toPeriod: m.toPeriod,
      course: course.classCode,
      code: course.courseCode.isEmpty ? null : course.courseCode,
      week: week,
      tint: tint,
    );

/// 课程详情里的空位拿到的：哪门课，从某一节点开的带上那一节（[lesson]）。
CourseProps courseProps(CourseTask? course, LessonProps? lesson) => CourseProps(
      name: course?.courseName ?? lesson!.name,
      course: course?.classCode,
      code: course == null || course.courseCode.isEmpty ? null : course.courseCode,
      className: course?.className,
      teachers: course?.teachers ?? lesson!.teachers,
      room: lesson?.room,
      date: lesson?.date,
      week: lesson?.week,
      weekday: lesson?.weekday,
      fromPeriod: lesson?.fromPeriod,
      toPeriod: lesson?.toPeriod,
    );

/// 日程里的一节课交给插件的样子，与 [lessonProps] 一致。[course] 是课表里的那门，门户有、课表里没有的为 null。
/// 别的日程、对不上节次的为 null。
/// [dated] 为 false 时课表对不上日期，日期不给。
LessonProps? lessonOfEvent(AgendaEvent e, Timetable timetable, CourseTask? course, {int? tint, bool dated = true}) {
  if (e.kind != EventKind.course || e.allDay || timetable.meetings.isEmpty) return null;
  Duration clock(DateTime t) => Duration(hours: t.hour, minutes: t.minute);
  final periods = [
    for (final p in timetable.periodsOf(timetable.meetings.first))
      if (p.from < clock(e.end) && clock(e.start) < p.to) p.index,
  ];
  if (periods.isEmpty) return null;
  return LessonProps(
    name: course?.courseName ?? e.title,
    room: e.place ?? '',
    teachers: course?.teachers ?? e.details.where((d) => d.label == 'teacher').firstOrNull?.value ?? '',
    weekday: e.start.weekday,
    fromPeriod: periods.first,
    toPeriod: periods.last,
    course: course?.classCode,
    code: course == null || course.courseCode.isEmpty ? null : course.courseCode,
    date: dated ? dateOf(e.start) : null,
    week: timetable.weekOf(e.start),
    tint: tint,
  );
}

/// 某个学期的课程清单。没有排课的课（免修免考一类）日程里没有它们的位置，在这里看得到。
class CourseListSheet extends StatelessWidget {
  const CourseListSheet({super.key, required this.timetable, required this.onTap});

  final Timetable timetable;
  final void Function(CourseTask) onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucSheetFrame(
      title: timetable.term.name,
      children: [
        RucSheetGroup(
          children: [
            for (final course in timetable.courses)
              RucSheetOption(
                label: course.className,
                meta: _scheduled(timetable, course)
                    ? [course.teachers, _placement(l10n, timetable, course)].where((s) => s.isNotEmpty).join('，')
                    : l10n.timetableUnscheduled,
                chevron: true,
                onTap: () => onTap(course),
              ),
          ],
        ),
      ],
    );
  }
}

/// 一门课的详情。
class CourseSheet extends StatelessWidget {
  const CourseSheet({
    super.key,
    required this.timetable,
    required this.course,
    required this.meeting,
    required this.week,
  });

  final Timetable timetable;
  final CourseTask course;
  final int week;

  /// 从表上点进来时带着那一块，从清单点进来时没有。带着的时候多说一句这一块是
  /// 星期几第几节——同一门课一周可能不止一块。
  final Meeting? meeting;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final block = meeting;

    // 先说什么时候、在哪儿上，再说这门课本身。
    final when = _facts([
      if (block != null) ...[
        (
          l10n.timetableFieldTime,
          '${weekdayName(l10n, block.weekday)} '
              '${l10n.timetablePeriods(block.fromPeriod, block.toPeriod)}'
        ),
        (l10n.timetableFieldRoom, block.room),
        (l10n.timetableFieldWeeks, formatWeeks(l10n, block.weeksLabel)),
      ] else
        (
          l10n.timetableFieldTime,
          _scheduled(timetable, course) ? _placement(l10n, timetable, course) : l10n.timetableUnscheduled
        ),
      if (course.firstDay != null) (l10n.timetableFieldFirstDay, l10n.timetableFieldDay(course.firstDay!)),
    ]);
    final about = _aboutCourse(l10n, course);

    return RucSheetFrame(
      title: course.courseName,
      children: [
        if (when.isNotEmpty) RucSheetGroup(children: when),
        PluginSlot(
          point: lessonDetail,
          data: courseProps(course, block == null ? null : lessonProps(block, course, week: week)),
        ),
        TodosAbout(link: AgendaLink(to: courseId(course.className), title: course.courseName)),
        if (about.isNotEmpty) RucSheetGroup(children: about),
      ],
    );
  }
}

/// 空的字段整行不出现。摆一行「开课单位」后面什么都没有，比不摆更难读。
List<Widget> _facts(List<(String, String)> pairs) => [
      for (final (label, value) in pairs)
        if (value.isNotEmpty) RucSheetFact(label: label, value: value),
    ];

List<Widget> _aboutCourse(L10n l10n, CourseTask course, {bool teachers = true}) => _facts([
      if (teachers) (l10n.timetableFieldTeachers, course.teachers),
      (l10n.timetableFieldClass, course.className),
      (l10n.timetableFieldCourseCode, course.courseCode),
      (l10n.timetableFieldDepartment, course.department),
      (l10n.timetableFieldCampus, course.campus),
      (l10n.timetableFieldMode, course.mode),
      (l10n.timetableFieldRemark, course.remark),
    ]);

/// 某一节课的详情里，这门课本身的几行。教师已经在上面写过。
List<Widget> courseFacts(L10n l10n, Timetable timetable, CourseTask course) => [
      ..._facts([
        (l10n.timetableFieldTime, _scheduled(timetable, course) ? _placement(l10n, timetable, course) : ''),
      ]),
      ..._aboutCourse(l10n, course, teachers: false),
    ];

/// 这门课有没有排课：研究生系统看它自己给的上课时间地点，本科教务没给那一段，
/// 看有没有排课块。
bool _scheduled(Timetable timetable, CourseTask course) =>
    course.scheduled || timetable.meetingsOf(course).isNotEmpty;

/// 上课时间地点。研究生系统给了拼好的一段就照用；没给（本科教务）就用排课块拼，
/// 每块「周次 星期 节次 教室」。
String _placement(L10n l10n, Timetable timetable, CourseTask course) {
  if (course.placement.isNotEmpty) return course.placement;
  return [
    for (final m in timetable.meetingsOf(course))
      [
        formatWeeks(l10n, m.weeksLabel),
        weekdayName(l10n, m.weekday),
        l10n.timetablePeriods(m.fromPeriod, m.toPeriod),
        m.room,
      ].where((s) => s.isNotEmpty).join(' '),
  ].join('；');
}
