import '../l10n/l10n.dart';
import '../systems/undergraduate/exams.dart';

/// 把发布时间写成列表里那一行附注的样子。
///
/// 近处给时刻、远处给日期：一条今天下午发的通知，「18:43」比「2026年8月31日」
/// 有用；一条去年的通知反过来。年份只在跨年时出现。
String formatMoment(L10n l10n, DateTime at, {DateTime? now}) =>
    switch (_distanceInDays(at, now)) {
      0 => l10n.momentToday(at),
      1 => l10n.momentYesterday(at),
      _ when at.year == (now ?? DateTime.now()).year => l10n.momentThisYear(at),
      _ => l10n.momentEarlier(at),
    };

/// 同上，但要塞进一行的右端，只能更短。
///
/// 与 [formatMoment] 的差别只在「今天」「昨天」：那里能写「昨天 18:43」，这里
/// 位置不够，时刻让位给日期。
String formatMomentShort(L10n l10n, DateTime at, {DateTime? now}) =>
    switch (_distanceInDays(at, now)) {
      0 => l10n.momentShortToday(at),
      1 => l10n.momentShortYesterday,
      _ when at.year == (now ?? DateTime.now()).year =>
        l10n.momentShortThisYear(at),
      _ => l10n.momentShortEarlier(at),
    };

/// 只写日期：「11月29日」，跨年时带年份。用在确认框正文这类要写全的地方；表头等
/// 窄处有意写成「9/7」的不走这里。
String formatDate(L10n l10n, DateTime at, {DateTime? now}) =>
    at.year == (now ?? DateTime.now()).year ? l10n.momentThisYear(at) : l10n.momentEarlier(at);

/// 前后不到一年的日子只写月日，跨年也不带年份：「12月26日应还，可续借至 1月8日」不会认错。隔得
/// 更远的照 [formatDate] 带上。
String formatNearDate(L10n l10n, DateTime at, {DateTime? now}) =>
    at.difference(now ?? DateTime.now()).inDays.abs() < 300 ? l10n.momentThisYear(at) : l10n.momentEarlier(at);

/// 「…更新」那句注脚。按远近分开写，而不是把 [formatMomentShort] 塞进一句话：
/// 中文里「14:00 更新」要空格、「昨天更新」「11月26日更新」不要，一句模板顾不全。
String formatUpdated(L10n l10n, DateTime at, {DateTime? now}) =>
    switch (_distanceInDays(at, now)) {
      0 => l10n.timetableStaleToday(at),
      1 => l10n.timetableStaleYesterday,
      _ when at.year == (now ?? DateTime.now()).year => l10n.timetableStaleThisYear(at),
      _ => l10n.timetableStaleEarlier(at),
    };

/// 课的周次：「1-4、6-16 周」。
///
/// [weeks] 是 `Meeting.weeksLabel` 那种写法（「1-4,6-16」）。几段之间按语言换成列举
/// 的标点（中文用顿号），数字与「周」之间照规范空一格。
String formatWeeks(L10n l10n, String weeks) =>
    l10n.timetableWeeksLabel(weeks.split(',').join(l10n.timetableWeeksSeparator));

/// 相差几个自然日。按日期算而不是按小时算：凌晨一点发的通知属于「今天」，
/// 哪怕它离现在不到两小时。
int _distanceInDays(DateTime at, DateTime? now) {
  final today = now ?? DateTime.now();
  return DateTime(today.year, today.month, today.day)
      .difference(DateTime(at.year, at.month, at.day))
      .inDays;
}

/// 一场考试的开考时刻：「12月28日 14:00」。读不出时写学校给的原文。
String examTimeText(L10n l10n, Exam exam) => switch (exam.slot) {
      final slot? => l10n.agendaDayTime(
          formatDate(l10n, slot.day, now: slot.day), _hourMinute(slot.from)),
      null => exam.time,
    };

/// 考试的钟点：「14:00」，学校给了结束时间的是「14:00–16:00」。
String examClockText(ExamSlot slot) =>
    slot.endKnown ? '${_hourMinute(slot.from)}–${_hourMinute(slot.to)}' : _hourMinute(slot.from);

String _hourMinute(Duration at) =>
    '${'${at.inHours}'.padLeft(2, '0')}:${'${at.inMinutes % 60}'.padLeft(2, '0')}';
