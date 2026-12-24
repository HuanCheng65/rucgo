/// 日程页要画的一整段日子：每天有什么，和点了以后做什么。
library;

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../systems/graduate/timetable.dart';
import '../../systems/portal/schedule.dart';

/// 一天分三栏，按开始的时刻放：12:00 以前、18:00 以前、再往后。
enum DayPart {
  morning(8 * 60),
  afternoon(14 * 60),
  evening(19 * 60);

  const DayPart(this.usual);

  /// 点这一栏的空处添加日程，从几点起（分钟）。
  final int usual;

  static DayPart of(int minutes) => minutes < 12 * 60
      ? morning
      : minutes < 18 * 60
      ? afternoon
      : evening;

  String label(L10n l10n) => switch (this) {
    morning => l10n.scheduleMorning,
    afternoon => l10n.scheduleAfternoon,
    evening => l10n.scheduleEvening,
  };
}

/// [t] 在 [day] 这一天的第几分钟。早于这天的是 0，晚于这天的是 1440。
int minuteOn(DateTime day, DateTime t) => t.isBefore(day)
    ? 0
    : dateOf(t) != day
    ? 24 * 60
    : t.hour * 60 + t.minute;

final _breakStarts = RegExp('[寒暑]假开始');

/// 这学期到第几周：校历写了哪天放寒暑假的到那天为止，没写的到最后一个考试周，再没有就到最后一次课。
///
/// **不能用 [Timetable.weekCount]**：研究生系统的周次位图不管哪学期都是三十位，课只到第十六周。
int teachingWeeksOf(Timetable timetable, CalendarNotes notes) {
  var last = 0;
  for (final m in timetable.meetings) {
    final week = m.weeks.lastIndexOf('1') + 1;
    if (week > last) last = week;
  }
  final monday = timetable.firstMonday;
  if (monday == null) return last;
  for (var i = last * 7; i < timetable.weekCount * 7; i++) {
    final on = notes.on(addDays(monday, i));
    // 星期一开始放假的，那一周已经是假期。
    if (on.any(_breakStarts.hasMatch)) return (i + 6) ~/ 7;
    if (on.contains('考试周')) last = i ~/ 7 + 1;
  }
  return last;
}

class SchedulePlan {
  SchedulePlan({
    required this.firstMonday,
    required this.weeks,
    required this.teachingWeeks,
    this.dated = true,
    Iterable<AgendaEvent> events = const [],
    Iterable<AgendaTodo> todos = const [],
    List<String> Function(DateTime day)? notesOn,
    required this.tintOf,
    this.lessonOf = _noLesson,
    required this.onEvent,
    required this.onTodo,
  }) {
    for (final e in [...events]..sort((a, b) => a.start.compareTo(b.start))) {
      final last = lastDay;
      var day = dateOf(e.start);
      if (day.isBefore(firstMonday)) day = firstMonday;
      for (; !day.isAfter(last) && e.on(day); day = addDays(day, 1)) {
        (_events[day] ??= []).add(e);
      }
    }
    for (final t in todos) {
      if (t.due?.date case final day?) (_todos[day] ??= []).add(t);
    }
    if (notesOn != null) {
      for (var i = 0; i < weeks * 7; i++) {
        final day = addDays(firstMonday, i);
        if (notesOn(day) case final notes when notes.isNotEmpty) _notes[day] = notes;
      }
    }
  }

  final DateTime firstMonday;

  /// 一共排几周。[teachingWeeks] 以后是假期。
  final int weeks;
  final int teachingWeeks;

  /// 课表对得上日期。对不上的只画课，[firstMonday] 是凑数的，不能写出来。
  final bool dated;

  final CourseTint? Function(AgendaEvent) tintOf;

  /// 是一节课时交给插件的样子；别的日程为 null，插件照日程包。
  final LessonProps? Function(AgendaEvent) lessonOf;
  static LessonProps? _noLesson(AgendaEvent _) => null;

  final void Function(AgendaEvent) onEvent;
  final void Function(AgendaTodo) onTodo;

  final _events = <DateTime, List<AgendaEvent>>{};
  final _todos = <DateTime, List<AgendaTodo>>{};
  final _notes = <DateTime, List<String>>{};

  DateTime get lastDay => addDays(firstMonday, weeks * 7 - 1);

  /// [week] 从 1 起。
  DateTime mondayOfWeek(int week) => addDays(firstMonday, (week - 1) * 7);

  /// 不在这一段里是 null。
  int? weekOf(DateTime day) {
    final days = daysBetween(firstMonday, day);
    return days < 0 || days >= weeks * 7 ? null : days ~/ 7 + 1;
  }

  /// 带时刻的，按开始的先后。
  List<AgendaEvent> timedOn(DateTime day) => [
    for (final e in _events[day] ?? const <AgendaEvent>[])
      if (!e.allDay) e,
  ];

  List<AgendaEvent> allDayOn(DateTime day) => [
    for (final e in _events[day] ?? const <AgendaEvent>[])
      if (e.allDay) e,
  ];

  List<AgendaTodo> todosOn(DateTime day) => _todos[day] ?? const [];

  /// 周一到周五天天都有的备注，如「考试周」：写在这一周的标题旁，不每天重复。
  List<String> weekNotes(int week) {
    final monday = mondayOfWeek(week);
    return [
      for (final note in _notes[monday] ?? const <String>[])
        if ([for (var i = 1; i < 5; i++) addDays(monday, i)].every((d) => _notes[d]?.contains(note) ?? false)) note,
    ];
  }

  List<String> notesOn(DateTime day) {
    final notes = _notes[day] ?? const <String>[];
    if (notes.isEmpty) return notes;
    final whole = weekNotes(daysBetween(firstMonday, day) ~/ 7 + 1);
    return [for (final n in notes) if (!whole.contains(n)) n];
  }

  /// 没有日程，也没有截止的待办。
  bool freeOn(DateTime day) => !_events.containsKey(day) && !_todos.containsKey(day);

  /// 一整周什么都没有，连备注也没有。
  bool blankWeek(int week) {
    final monday = mondayOfWeek(week);
    return [for (var i = 0; i < 7; i++) addDays(monday, i)].every((d) => freeOn(d) && !_notes.containsKey(d));
  }

  /// 这一周叫什么，连着几周的给出 [to]。教学周以外的是假期，说不准是不是假期的（开学前后）没有
  /// 名字，只写日期。
  String? weekName(L10n l10n, int week, {int? to}) {
    if (week <= teachingWeeks) return to == null || to == week ? l10n.timetableWeek(week) : l10n.scheduleWeeks(week, to);
    return switch (mondayOfWeek(week).month) {
      1 || 2 => l10n.scheduleWinterBreak,
      7 || 8 => l10n.scheduleSummerBreak,
      _ => null,
    };
  }

  /// 在 [day] 的 [part] 那一栏添加，默认哪一段：从那一栏平常开始的时刻起一个半小时，已经有
  /// 安排的往后让。
  (DateTime, DateTime) slotIn(DateTime day, DayPart part) {
    const length = 90;
    var from = part.usual;
    for (final e in timedOn(day)) {
      final (start, end) = (minuteOn(day, e.start), minuteOn(day, e.end));
      if (start < from + length && end > from) from = end;
    }
    if (from + length > 24 * 60) from = 24 * 60 - length;
    DateTime at(int minutes) => DateTime(day.year, day.month, day.day, 0, minutes);
    return (at(from), at(from + length));
  }
}
