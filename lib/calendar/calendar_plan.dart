/// 系统日历里该有哪些日程：从课表、校历、考试安排算出来，不碰日历本身。
///
/// 每条日程有一个稳定的键，同步时按键与上次写进去的那份比，见 `calendar_diff.dart`。
/// 键里只放「是哪一次课、哪一场考试」，不放会改的东西（教室、时刻、座位号）：
/// 那些变了是同一条日程要更新，不是删掉一条再加一条。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';

import '../agenda/agenda.dart';
import '../agenda/repeat.dart' show addDays;
import '../l10n/l10n.dart';
import '../systems/graduate/timetable.dart';
import '../systems/portal/schedule.dart';
import '../systems/undergraduate/exams.dart';
import '../ui/format.dart';

/// 日历里的几类日程。键的前缀区分它们，各自单独同步：考试那边取不到时，课表照常
/// 更新，反过来也一样。
enum CalendarScope {
  courses('course:'),
  exams('exam:'),
  personal('own:');

  const CalendarScope(this.prefix);

  final String prefix;
}

/// 要写进日历的一条日程。
class PlannedEvent {
  const PlannedEvent({
    required this.key,
    required this.title,
    required this.location,
    required this.notes,
    required this.start,
    required this.end,
    this.allDay = false,
  });

  final String key;
  final String title;

  /// 没有地点时为 null（考场还没排）。
  final String? location;
  final String notes;

  /// 起止时刻，UTC。全天的是第一天与最后一天的后一天，只看日期。
  final DateTime start;
  final DateTime end;
  final bool allDay;

  /// 内容的摘要。与上次写进去的那份不同就要更新。
  String get fingerprint => md5
      .convert(utf8.encode([
        title,
        location ?? '',
        notes,
        start.toUtc().toIso8601String(),
        end.toUtc().toIso8601String(),
        // 只在全天时写：别的日程的摘要与以前存下的一样，不必全部更新一遍。
        if (allDay) 'allDay',
      ].join('\u0000')))
      .toString();
}

/// 学校的时刻一律是北京时间。日历存的是时刻，按手机当前的时区换算会在出差、
/// 改了时区时整体错开，所以这里直接按东八区算。中国不实行夏令时，偏移是定值。
const calendarTimeZone = 'Asia/Shanghai';

DateTime beijingTime(DateTime day, Duration clock) =>
    DateTime.utc(day.year, day.month, day.day).add(clock).subtract(const Duration(hours: 8));

DateTime _date(DateTime d) => DateTime(d.year, d.month, d.day);

String _ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// 校历对这学期课表的改动：哪些天放假不上课，哪些天按另一天的课上。
class TermAdjustments {
  const TermAdjustments({required this.holidays, required this.makeups, required this.unreadable});

  const TermAdjustments.none()
      : holidays = const {},
        makeups = const {},
        unreadable = const [];

  /// 放假的日子。
  final Set<DateTime> holidays;

  /// 调课：那一天 → 按哪一天的课上。
  final Map<DateTime, DateTime> makeups;

  /// 看着像调课、却读不懂的校历条目（日期与原文）。这些天按原课表写，并在设置页
  /// 说出来。
  final List<({DateTime day, String title})> unreadable;
}

const _weekdays = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7};

/// 「上星期二的课」「上周二的课」。
final _byWeekday = RegExp(r'^上(?:星期|周)([一二三四五六日天])的课$');

/// 「上10月6日的课」「上10月6日（星期二）的课」。
final _byDate = RegExp(r'^上(\d{1,2})月(\d{1,2})日(?:[（(](?:星期|周)([一二三四五六日天])[）)])?的课$');

/// 别的写法里有这些字，多半也是调课，读不懂要说出来，不能当作没有。
final _looksLikeMakeup = RegExp(r'的课|调课|补课|调休');

/// 从 [from] 到 [to]（含）的校历里读出放假与调课。
///
/// 放假：标题以「放假」结尾（「国庆节放假」）。调课：「上星期二的课」指那天上星期二
/// 的全部课。被替换的是哪一个星期二，校历没写日期时取离调课日最近的、放假的那个
/// 星期二；附近没有放假的星期二，就取同一周的星期二。写了日期的照日期。
TermAdjustments readAdjustments(CalendarNotes notes, {required DateTime from, required DateTime to}) {
  final holidays = <DateTime>{};
  final makeupTitles = <DateTime, String>{};
  for (var d = _date(from); !d.isAfter(_date(to)); d = DateTime(d.year, d.month, d.day + 1)) {
    for (final title in notes.on(d)) {
      if (title.endsWith('放假')) {
        holidays.add(d);
      } else if (_looksLikeMakeup.hasMatch(title)) {
        // 同一天两条调课说法，不知道该照哪一条。
        makeupTitles[d] = makeupTitles.containsKey(d) ? '${makeupTitles[d]}；$title' : title;
      }
    }
  }

  final makeups = <DateTime, DateTime>{};
  final unreadable = <({DateTime day, String title})>[];
  makeupTitles.forEach((day, title) {
    final follows = _makeupSource(day, title, holidays);
    if (follows == null) {
      unreadable.add((day: day, title: title));
    } else {
      makeups[day] = follows;
    }
  });
  unreadable.sort((a, b) => a.day.compareTo(b.day));
  return TermAdjustments(holidays: holidays, makeups: makeups, unreadable: unreadable);
}

DateTime? _makeupSource(DateTime day, String title, Set<DateTime> holidays) {
  if (_byWeekday.firstMatch(title) case final m?) {
    final weekday = _weekdays[m[1]]!;
    final candidates = [for (final h in holidays) if (h.weekday == weekday) h]
      ..sort((a, b) {
        final da = a.difference(day).inDays.abs();
        final db = b.difference(day).inDays.abs();
        return da != db ? da.compareTo(db) : a.compareTo(b);
      });
    if (candidates.isNotEmpty) return candidates.first;
    return DateTime(day.year, day.month, day.day - day.weekday + weekday);
  }
  if (_byDate.firstMatch(title) case final m?) {
    final month = int.parse(m[1]!);
    final date = int.parse(m[2]!);
    // 校历只写月日。取离调课日最近的那一年：十二月底补一月初的课也对得上。
    final candidates = [
      for (final year in [day.year - 1, day.year, day.year + 1]) DateTime(year, month, date),
    ].where((d) => d.month == month && d.day == date).toList()
      ..sort((a, b) => a.difference(day).inDays.abs().compareTo(b.difference(day).inDays.abs()));
    if (candidates.isEmpty) return null;
    final source = candidates.first;
    // 括号里的星期与日期对不上，就不知道该信哪一个。
    if (m[3] case final w? when _weekdays[w] != source.weekday) return null;
    return source;
  }
  return null;
}

/// 课表里排在某一天的一次课。[follows] 是调课时被替换的那天，平常为 null。
typedef DatedMeeting = ({DateTime day, Meeting meeting, DateTime? follows});

/// 课表展开成一天一天的课，已按校历去掉放假、换上调课。
///
/// 每个教学周的每一天：放假不写；调课那天写被替换那天所在周、那个星期几的课，它
/// 自己原来的课不写。给了 [from]、[to] 就只展开这几天（含两端）。推不出第一周的
/// 日期就无从展开，直接抛。
List<DatedMeeting> expandMeetings(Timetable timetable, TermAdjustments adjustments,
    {DateTime? from, DateTime? to}) {
  final monday = timetable.firstMonday;
  if (monday == null) {
    throw StateError('${timetable.term.code} 学期的课表推不出第一周的日期，展开不成日程');
  }
  final out = <DatedMeeting>[];
  for (var week = 1; week <= timetable.weekCount; week++) {
    for (var weekday = 1; weekday <= DateTime.daysPerWeek; weekday++) {
      // 按年月日数，不加 Duration：手机在有夏令时的时区里，加 24 小时可能落到前一天。
      final day = DateTime(monday.year, monday.month, monday.day + (week - 1) * 7 + weekday - 1);
      if (from != null && day.isBefore(_date(from))) continue;
      if (to != null && day.isAfter(_date(to))) continue;
      if (adjustments.holidays.contains(day)) continue;
      final follows = adjustments.makeups[day];
      final source = follows ?? day;
      final sourceWeek = timetable.weekOf(source);
      if (sourceWeek == null) continue;
      final meetings = follows == null
          ? timetable.on(week: sourceWeek, weekday: source.weekday)
          : _makeupMeetings(timetable, sourceWeek, source);
      for (final meeting in meetings) {
        out.add((day: day, meeting: meeting, follows: follows));
      }
    }
  }
  return out;
}

/// 一次课在 [day] 那天的起止时刻（北京时间的钟点，不带时区）。节次方案里没有那一
/// 节就抛。
(Duration, Duration) meetingClock(Timetable timetable, Meeting meeting) {
  final periods = timetable.periodsOf(meeting);
  Period period(int index) => periods.firstWhere((p) => p.index == index,
      orElse: () => throw FormatException('节次方案 ${meeting.planCode} 里没有第 $index 节'));
  return (period(meeting.fromPeriod).from, period(meeting.toPeriod).to);
}

/// 课表展开成一次一次的课，写进日历用。见 [expandMeetings]。
List<PlannedEvent> planCourses(Timetable timetable, TermAdjustments adjustments, L10n l10n) {
  final dateFormat = DateFormat.MMMEd(l10n.localeName);
  return [
    for (final (:day, :meeting, :follows) in expandMeetings(timetable, adjustments))
      if (timetable.courseOf(meeting) case final course)
        if (meetingClock(timetable, meeting) case (final start, final end))
          PlannedEvent(
            key: '${CalendarScope.courses.prefix}${timetable.term.code}:${meeting.classCode}:'
                '${_ymd(day)}:${meeting.fromPeriod}',
            title: course.courseName,
            location: meeting.room.isEmpty ? null : meeting.room,
            notes: [
              if (follows != null) l10n.calendarMakeupNote(dateFormat.format(follows)),
              if (course.teachers.isNotEmpty) '${l10n.timetableFieldTeachers}：${course.teachers}',
              '${l10n.timetablePeriods(meeting.fromPeriod, meeting.toPeriod)} · ${formatWeeks(l10n, meeting.weeksLabel)}',
            ].join('\n'),
            start: beijingTime(day, start),
            end: beijingTime(day, end),
          ),
  ];
}

/// 调课日要上的课：被替换那天（星期几、第几周）的课。
///
/// 被替换的那天通常放假，课表里那一周常常已经空出来了（「1-4,6-16周」）：学校在排
/// 课时就扣掉了放假那次，而调课日补的正是这一次。所以这门课在那一周没课、前后两周
/// 都上的，也算它那天有课。
List<Meeting> _makeupMeetings(Timetable timetable, int week, DateTime source) => [
      for (final meeting in timetable.meetings)
        if (meeting.weekday == source.weekday &&
            (meeting.inWeek(week) || (meeting.inWeek(week - 1) && meeting.inWeek(week + 1))))
          meeting,
    ];

/// 自己添加的日程，过去一年到往后半年的。重复的一次写一条：放假跳过、单独改过的那几次，
/// 系统日历的重复规则表达不了。
List<PlannedEvent> planPersonal(List<AgendaEvent> Function(DateTime from, DateTime to) events, DateTime today) => [
      for (final e in events(addDays(today, -365), addDays(today, 180)))
        PlannedEvent(
          key: '${CalendarScope.personal.prefix}${e.id}',
          title: e.title,
          location: e.place,
          notes: '',
          start: e.allDay ? e.start : _beijing(e.start),
          end: e.allDay ? e.end : _beijing(e.end),
          allDay: e.allDay,
        ),
    ];

DateTime _beijing(DateTime t) => beijingTime(t, Duration(hours: t.hour, minutes: t.minute));

/// 考试排成的日程，以及读不出时刻、这次不动的那几场。
class ExamPlan {
  const ExamPlan({required this.events, required this.unreadable});

  final List<PlannedEvent> events;

  /// 考试时间读不懂的那几场。日历里已有的照旧留着，不删也不改。
  final List<({String key, String course, String time})> unreadable;
}

String _clockText(Duration at) =>
    '${'${at.inHours}'.padLeft(2, '0')}:${'${at.inMinutes % 60}'.padLeft(2, '0')}';

ExamPlan planExams(List<(ExamBatch, List<Exam>)> batches, L10n l10n) {
  final events = <PlannedEvent>[];
  final unreadable = <({String key, String course, String time})>[];
  final seen = <String>{};
  for (final (batch, exams) in batches) {
    for (final exam in exams) {
      // 考试没有编号。同一批里一个教学班只考一场，用批次加教学班认它；考场、时刻
      // 改了还是这一场。
      final key = '${CalendarScope.exams.prefix}${batch.id}:${exam.className ?? exam.course}';
      if (!seen.add(key)) {
        throw StateError('「${batch.name}」里「${exam.className ?? exam.course}」有两场考试，认不出哪一场是哪一场');
      }
      final slot = exam.slot;
      if (slot == null) {
        unreadable.add((key: key, course: exam.course, time: exam.time));
        continue;
      }
      final (:day, :from, :to, :endKnown) = slot;
      events.add(PlannedEvent(
        key: key,
        title: endKnown
            ? l10n.calendarExamTitle(exam.course)
            : l10n.calendarExamTitleFrom(exam.course, _clockText(from)),
        location: exam.room,
        notes: [
          if (exam.seat case final seat?) l10n.calendarExamSeat(seat),
          ?exam.className,
          batch.name,
          if (!endKnown) l10n.calendarExamNoEnd,
        ].join('\n'),
        start: beijingTime(day, from),
        end: beijingTime(day, to),
      ));
    }
  }
  return ExamPlan(events: events, unreadable: unreadable);
}
