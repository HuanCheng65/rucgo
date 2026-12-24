/// 学校各系统的数据换成统一模型里的日程与待办。都是纯函数，取数在 `state/agenda.dart`。
library;

import '../calendar/schedule_fill.dart';
import '../systems/booking/booking.dart';
import '../systems/evaluation.dart';
import '../systems/finance/finance.dart';
import '../systems/graduate/timetable.dart';
import '../systems/portal/schedule.dart';
import '../systems/repair/repair.dart';
import '../systems/undergraduate/exams.dart';
import 'agenda.dart';

/// 门户说明里的教师与节次：「课程:网络与通信01;上课时间：星期1 第7～9节;老师:鄂金龙」。
final _teacher = RegExp(r'老师:(.+)$');
final _periods = RegExp(r'第(\d+)[～~-](\d+)节');

/// 门户日程（已补课，见 `calendar/schedule_fill.dart`）：课、校历与门户上的个人日程，按
/// [days] 的次序。[courseNames] 是班级名 → 课程名，查不到就用班级名。
List<AgendaEvent> schoolEvents(Iterable<ScheduleDay> days, {Map<String, String> courseNames = const {}}) => [
      for (final day in days)
        for (final e in day.events) _event(e, courseNames),
    ];

AgendaEvent _event(ScheduleEvent e, Map<String, String> courseNames) {
  final (source, kind) = switch (e.categoryId) {
    ScheduleEvent.courseCategory => (AgendaSource.courses, EventKind.course),
    CalendarNotes.category => (AgendaSource.calendar, EventKind.calendar),
    _ => (AgendaSource.portal, EventKind.other),
  };
  final isCourse = kind == EventKind.course;
  final day = DateTime(e.from.year, e.from.month, e.from.day);
  final periods = isCourse ? _periods.firstMatch(e.note) : null;
  final teacher = (isCourse ? _teacher.firstMatch(e.note)?.group(1)?.trim() : null) ?? '';
  return AgendaEvent(
    // 门户不给编号。同一个班级、同一刻开始的只会是同一节；教室改了编号不变。
    id: '$source:${e.title}@${e.from.toIso8601String()}',
    title: isCourse ? courseNames[e.title] ?? e.title : e.title,
    source: source,
    kind: kind,
    series: isCourse ? courseId(e.title) : null,
    place: e.location.isEmpty ? null : e.location,
    start: e.allDay ? day : e.from,
    end: e.allDay ? DateTime(day.year, day.month, day.day + 1) : e.to,
    allDay: e.allDay,
    busy: kind != EventKind.calendar,
    details: [
      if (periods != null) (label: 'periods', value: '${periods[1]}–${periods[2]}'),
      if (teacher.isNotEmpty) (label: 'teacher', value: teacher),
      if (isCourse) (label: 'class', value: e.title),
    ],
  );
}

/// 课表从 [from] 到 [to]（含）这几天的日程，形状与门户给的相同：放假不排、调课换过、每天
/// 带着校历。门户那边还没取到，或者看的是别的学期时用它。推不出第一周的日期时只有校历。
List<ScheduleDay> timetableDays(Timetable timetable, CalendarNotes notes, DateTime from, DateTime to) =>
    fillFromTimetable([
      for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1))
        ScheduleDay(day: d, events: [
          for (final title in notes.on(d))
            ScheduleEvent(
              title: title,
              location: '',
              note: '',
              category: '',
              categoryId: CalendarNotes.category,
              from: d,
              to: DateTime(d.year, d.month, d.day, 23, 59),
            ),
        ]),
    ], timetable, termNotes: notes);

/// 考试。时间读不懂的不编，把原文列在 [unreadable] 里。
({List<AgendaEvent> events, List<String> unreadable}) examEvents(List<(ExamBatch, List<Exam>)> batches) {
  final events = <String, AgendaEvent>{};
  final unreadable = <String>[];
  for (final (batch, exams) in batches) {
    for (final exam in exams) {
      final slot = exam.slot;
      if (slot == null) {
        unreadable.add('${exam.course} ${exam.time}');
        continue;
      }
      final className = exam.className;
      final id = '${AgendaSource.exams}:${batch.id}:${className ?? exam.course}:${exam.session}';
      events[id] = AgendaEvent(
        id: id,
        title: exam.course,
        source: AgendaSource.exams,
        kind: EventKind.exam,
        start: slot.day.add(slot.from),
        end: slot.day.add(slot.to),
        endKnown: slot.endKnown,
        place: exam.room,
        about: [if (className != null) AgendaLink(to: courseId(className), title: exam.course)],
        open: 'exams',
        details: [
          if (exam.seat case final seat?) (label: 'seat', value: seat),
          (label: 'batch', value: batch.name),
        ],
      );
    }
  }
  return (events: [...events.values], unreadable: unreadable);
}

/// 还有效的预约。
List<AgendaEvent> bookingEvents(List<Reservation> records) => [
      for (final r in records)
        if (r.active)
          AgendaEvent(
            id: '${AgendaSource.bookings}:${r.site.system.id.name}-${r.id}',
            title: r.roomName,
            source: AgendaSource.bookings,
            kind: EventKind.booking,
            start: r.date.add(r.from),
            end: r.date.add(r.to),
            open: 'reservations',
            details: [if (r.statusText.isNotEmpty) (label: 'status', value: r.statusText)],
          ),
    ];

/// 开着的评教批次里还有没提交的，一个批次一条，全部提交后就没有了。[title] 由门数写成标题。
AgendaTodo evaluationTodo(EvaluationBatch batch, int pending, String Function(int) title) => AgendaTodo(
      id: '${AgendaSource.evaluation}:${batch.system.name}-${batch.id}',
      title: title(pending),
      source: AgendaSource.evaluation,
      due: TodoDue.day(batch.lastDay),
      open: 'evaluation',
      can: const {AgendaCan.hide},
    );

/// 该交还没交清的费用，一项一条，交清后就没有了。学校不给截止日期，所以没有截止。同一年度
/// 里同名的几笔合成一条。
List<AgendaTodo> feeTodos(List<FeeItem> owed, String Function(int year, String item) title) => [
      for (final (year, item) in {for (final f in owed) (f.year, f.item)})
        AgendaTodo(
          id: '${AgendaSource.fees}:$year:$item',
          title: title(year, item),
          source: AgendaSource.fees,
          open: 'fees',
          can: const {AgendaCan.hide},
        ),
    ];

/// 退回来要改了再交的报修，一单一条，重新提交后就没有了。被驳回、取消的没有可做的，不算。
List<AgendaTodo> repairTodos(List<RepairTicket> tickets, String Function(RepairKind) title) => [
      for (final t in tickets)
        if (t.toModify)
          AgendaTodo(
            id: '${AgendaSource.repair}:${t.processId}',
            title: title(t.kind),
            source: AgendaSource.repair,
            open: 'repair',
            openId: t.processId,
            can: const {AgendaCan.hide},
          ),
    ];
