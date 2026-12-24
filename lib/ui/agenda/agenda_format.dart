/// 日程与待办写成界面上的字、配成界面上的颜色。
library;

import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../miniapp/apps.dart' show miniAppByCaller;
import '../../state/agenda.dart' show AgendaTerm;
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

/// 起止：「今天 14:00–15:30」，跨天的两头都写日期，全天的只写日期，不知道结束的写「今天 14:00 开考」。
String eventTimeText(L10n l10n, AgendaEvent e, DateTime now) {
  if (e.allDay) {
    final first = dateOf(e.start), last = addDays(e.end, -1);
    return first == last
        ? fullDayText(l10n, first, now)
        : l10n.timetableWeekDates(first, last);
  }
  String at(DateTime t) => l10n.agendaDayTime(fullDayText(l10n, t, now), clockText(t));
  if (!e.endKnown) return l10n.agendaStartsAt(at(e.start));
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

/// 隔几周的写法：单周、双周，不知道学期从哪天起、或隔得更多时写「每 2 周」。每周都有是 null。
String? weeksText(L10n l10n, WeeklyRepeat rule, AgendaTerm? term) => switch (rule.every) {
      1 => null,
      2 when term != null => isOddWeek(rule.start, term) ? l10n.repeatOddWeeks : l10n.repeatEvenWeeks,
      final n => l10n.repeatEveryWeeks(n),
    };

bool isOddWeek(DateTime day, AgendaTerm term) => (daysBetween(term.firstMonday, mondayOf(day)) ~/ 7).isEven;

/// 重复规则：「单周周三，到学期末」「每次课前」「完成 7 天后」，null 是「不重复」。
String repeatText(L10n l10n, TodoRepeat? rule, {required AgendaTerm? term}) {
  String on(Set<int> weekdays) =>
      [for (final d in [...weekdays]..sort()) weekdayName(l10n, d)].join(l10n.listSeparator);
  switch (rule) {
    case null:
      return l10n.repeatNone;
    case BeforeEach(:final target):
      return target.startsWith(courseId('')) ? l10n.repeatEachClass : l10n.repeatEachTime;
    case AfterDone(:final days):
      return l10n.repeatAfterDays(days);
    case ByCalendar(:final repeat, :final until):
      final text = switch (repeat) {
        DailyRepeat(every: 1) => l10n.repeatDaily,
        DailyRepeat(:final every) => l10n.repeatEveryDays(every),
        WeeklyRepeat(:final weekdays, every: 1) =>
          weekdays.length == 7 ? l10n.repeatDaily : l10n.repeatWeeklyOn(on(weekdays)),
        WeeklyRepeat(:final weekdays) => l10n.repeatWeeksOn(weeksText(l10n, repeat, term)!, on(weekdays)),
        TermWeeksRepeat(:final weekdays, :final weeks) =>
          l10n.repeatWeeksOn(formatWeeks(l10n, ([...weeks]..sort()).join(',')), on(weekdays)),
        MonthlyRepeat(:final day) => l10n.repeatMonthlyOn(day),
      };
      return switch (until) {
        null => text,
        _ when until == term?.lastDay => l10n.repeatUntilTermEnd(text),
        _ => l10n.repeatUntil(text, formatDate(l10n, until, now: DateTime.now())),
      };
  }
}

/// 列表里重复待办的一行，截止与规则写在一起。[due] 是它的截止，没定为 null。
({String? due, String? rule}) repeatingDueText(L10n l10n, TodoRepeat rule, TodoDue? due, DateTime now,
    {required AgendaTerm? term}) {
  final text = dueText(l10n, due, now, short: true);
  final ruleText = repeatText(l10n, rule, term: term);
  if (rule is! BeforeEach || text == null) return (due: text, rule: ruleText);
  return (
    due: rule.target.startsWith(courseId('')) ? l10n.repeatEachClassAt(text) : l10n.repeatEachTimeAt(text),
    rule: null,
  );
}

/// 今天截止的与过了期的用强调色。
Color dueColor(RucColors c, TodoDue? due, DateTime now) =>
    due != null && daysBetween(now, due.date) <= 0 ? c.brand : c.textSecondary;

/// 同 [dueColor]；截止了、说不准交没交的不强调。
Color todoDueColor(RucColors c, AgendaTodo todo, DateTime now) =>
    todo.lapsed ? c.textSecondary : dueColor(c, todo.due, now);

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

/// 迷你应用的名字，已经删除的用它的编号。
String appName(String caller) => miniAppByCaller(caller)?.name ?? caller.substring('app:'.length);

/// 去往 [open]（功能登记处的编号）的按钮上写什么。
String? openText(L10n l10n, String? open) => switch (open) {
      'exams' => l10n.agendaOpenExams,
      'reservations' => l10n.agendaOpenBookings,
      'evaluation' => l10n.agendaOpenEvaluation,
      'handin' => l10n.agendaOpenHandin,
      final app? when AgendaSource.isApp(app) => l10n.agendaOpenApp,
      'fees' => l10n.agendaOpenFees,
      'repair' => l10n.agendaOpenRepair,
      'obe' => l10n.agendaOpenObe,
      _ => null,
    };
