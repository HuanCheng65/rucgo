/// 日程与待办写成界面上的字、配成界面上的颜色。
library;

import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../format.dart';

String weekdayName(L10n l10n, int weekday) => switch (weekday) {
      1 => l10n.weekdayMon,
      2 => l10n.weekdayTue,
      3 => l10n.weekdayWed,
      4 => l10n.weekdayThu,
      5 => l10n.weekdayFri,
      6 => l10n.weekdaySat,
      7 => l10n.weekdaySun,
      _ => throw ArgumentError.value(weekday, 'weekday', '星期只有 1 到 7'),
    };

String clockText(DateTime t) => '${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}';

/// 那一天的叫法：昨天、今天、明天，本周之内写星期几，再远写日期。
String dayText(L10n l10n, DateTime day, DateTime now) {
  final n = daysBetween(now, day);
  return switch (n) {
    -1 => l10n.agendaYesterday,
    0 => l10n.agendaToday,
    1 => l10n.agendaTomorrow,
    _ when n > 1 && mondayOf(day) == mondayOf(now) => weekdayName(l10n, day.weekday),
    // 半年以内的不会认错，跨了年也不写年份。
    _ when n > 0 && n < 180 => formatDate(l10n, day, now: day),
    _ => formatDate(l10n, day, now: now),
  };
}

/// 「12月24日 周四」，今天、明天就写今天、明天。
String fullDayText(L10n l10n, DateTime day, DateTime now) => daysBetween(now, day).abs() <= 1
    ? dayText(l10n, day, now)
    : l10n.agendaFullDay(formatDate(l10n, day, now: now), weekdayName(l10n, day.weekday));

/// 起止：「今天 14:00–15:30」，跨天的两头都写日期，全天的只写日期。
String eventTimeText(L10n l10n, AgendaEvent e, DateTime now) {
  if (e.allDay) {
    final first = dateOf(e.start), last = addDays(e.end, -1);
    return first == last
        ? fullDayText(l10n, first, now)
        : l10n.timetableWeekDates(first, last);
  }
  String at(DateTime t) => l10n.agendaDayTime(fullDayText(l10n, t, now), clockText(t));
  return dateOf(e.start) == dateOf(e.end)
      ? l10n.agendaTimeRange(fullDayText(l10n, e.start, now), clockText(e.start), clockText(e.end))
      : '${at(e.start)} – ${at(e.end)}';
}

/// 截止：「周五 22:00」「下次课前，明天 14:00」，没有截止是 null。[short] 用在窄处，不写
/// 「下次课前」。
String? dueText(L10n l10n, TodoDue? due, DateTime now, {bool short = false}) {
  if (due == null) return null;
  final day = dayText(l10n, due.date, now);
  final at = due.at;
  final text = at == null ? day : l10n.agendaDayTime(day, clockText(at));
  // 只有跟着课走的才叫「下次课前」。
  return !short && (due.anchor?.to.startsWith(courseId('')) ?? false) ? l10n.todoNextClassAt(text) : text;
}

/// 今天截止的与过了期的用强调色。
Color dueColor(RucColors c, TodoDue? due, DateTime now) =>
    due != null && daysBetween(now, due.date) <= 0 ? c.brand : c.textSecondary;

/// 一条日程的底色与字色：课用这门课的颜色，考试反色，其余白底。
({Color surface, Color text}) eventLook(RucColors c, AgendaEvent e, CourseTint? tint) => switch (e.kind) {
      EventKind.course when tint != null => (surface: tint.surface, text: tint.text),
      EventKind.exam => (surface: c.textPrimary, text: c.surface),
      _ => (surface: c.surface, text: c.textPrimary),
    };

String? detailLabel(L10n l10n, String label) => switch (label) {
      'teacher' => l10n.agendaFieldTeacher,
      'seat' => l10n.agendaFieldSeat,
      'periods' => l10n.agendaFieldPeriods,
      'class' => l10n.timetableFieldClass,
      'status' => l10n.agendaFieldStatus,
      'batch' => l10n.agendaFieldBatch,
      // 以后别的来源加进来的，没有叫法就不显示。
      _ => null,
    };

/// 去往 [open]（功能登记处的编号）的按钮上写什么。
String? openText(L10n l10n, String? open) => switch (open) {
      'exams' => l10n.agendaOpenExams,
      'reservations' => l10n.agendaOpenBookings,
      'evaluation' => l10n.agendaOpenEvaluation,
      'handin' => l10n.agendaOpenHandin,
      'obe' => l10n.agendaOpenObe,
      _ => null,
    };
