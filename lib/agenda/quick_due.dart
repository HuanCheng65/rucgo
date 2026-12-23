/// 随手写的一句里的截止：「明天交报告」「周五晚上10点前交实验」「下次课前看第三章」。
///
/// 只认写得明白的说法，拿不准就当没写：猜错了比没认出来更麻烦。认出来的先显示给用户看。
library;

import 'agenda.dart';
import 'repeat.dart';

class QuickDue {
  const QuickDue({required this.title, this.due, this.nextClass = false});

  /// 去掉截止那几个字以后的内容。去掉就什么都不剩的，留着原话。
  final String title;

  /// [nextClass] 时为 null，要知道是哪门课才算得出。
  final TodoDue? due;
  final bool nextClass;
}

const _digits = {'零': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10};

/// 「十」「十二」「二十三」与阿拉伯数字。
int? _number(String? s) {
  if (s == null) return null;
  if (int.tryParse(s) case final n?) return n;
  final ten = s.indexOf('十');
  if (ten < 0) return s.length == 1 ? _digits[s] : null;
  final high = ten == 0 ? 1 : _digits[s.substring(0, ten)];
  final low = ten == s.length - 1 ? 0 : _digits[s.substring(ten + 1)];
  return high == null || low == null ? null : high * 10 + low;
}

const _n = r'(?:\d{1,2}|[零一二两三四五六七八九十]{1,3})';
const _day = '(?<near>今天|今日|今晚|明天|明日|明晚|大后天|后天)'
    r'|(?<![每上到至])(?<which>本|这|下)?(?:周|星期|礼拜)(?<week>[一二三四五六日天])(?!\s*[到至\-~～、和])'
    '|(?<month>$_n)月(?<date>$_n)[日号]';
const _part = '(?<part>凌晨|早上|上午|中午|下午|傍晚|晚上|晚)';
const _clock = '(?<hour>$_n)(?:[:：](?<minute>\\d{2})|[点时](?!间)(?:(?<half>半)|(?<past>$_n)分?)?)';
/// 「前往」「前端」的「前」不是截止。
const _tail = r'\s*(?:之前|以前|前(?![往端面台期后来几]))?[，,。\s]*';

final _dated = RegExp('(?:$_day)(?:\\s*的?\\s*(?:$_part)?\\s*(?:$_clock)?)$_tail');

/// 没写哪天的，说了上午下午或写成 22:00 才认，免得把「3点建议」当成时间。
final _timed = RegExp('(?:$_part\\s*$_clock|(?<![\\d:：])(?<h>\\d{1,2})[:：](?<m>\\d{2})(?![\\d:：]))$_tail');
final _class = RegExp('下(?:一?次|一?节)(?:上)?课(?:之前|以前|前)[，,。\\s]*');

final _joined = RegExp(r'(?:^|[，,。；;、\s])(?:还有|另外|以及|然后)');

/// 看上去不止一件事：好几行、很长，或者用「还有」「另外」接着说。
bool looksLikeSeveral(String text) {
  final said = text.trim();
  return said.contains('\n') || said.runes.length > 40 || _joined.hasMatch(said);
}

QuickDue? quickDue(String text, DateTime now) {
  QuickDue made(RegExpMatch m, {TodoDue? due, bool nextClass = false}) {
    final rest = '${text.substring(0, m.start)}${text.substring(m.end)}'.trim().replaceAll(RegExp(r'[，,\s]+$'), '');
    return QuickDue(title: rest.isEmpty ? text.trim() : rest, due: due, nextClass: nextClass);
  }

  if (_class.firstMatch(text) case final m?) return made(m, nextClass: true);

  final today = dateOf(now);
  if (_dated.firstMatch(text) case final m?) {
    final day = _dayOf(m, today);
    if (day == null) return null;
    final near = m.namedGroup('near');
    final part = m.namedGroup('part') ?? (near == '今晚' || near == '明晚' ? '晚上' : null);
    if (m.namedGroup('hour') == null) return made(m, due: TodoDue.day(day));
    final past = m.namedGroup('past');
    final minute = m.namedGroup('half') != null ? 30 : _number(m.namedGroup('minute') ?? past ?? '0');
    final at = _at(day, _number(m.namedGroup('hour')), minute, part, written: m.namedGroup('minute') != null);
    return at == null ? null : made(m, due: at);
  }
  if (_timed.firstMatch(text) case final m?) {
    final bare = m.namedGroup('h');
    final minute = m.namedGroup('half') != null
        ? 30
        : _number(bare != null ? m.namedGroup('m') : m.namedGroup('minute') ?? m.namedGroup('past') ?? '0');
    final at = _at(today, _number(bare ?? m.namedGroup('hour')), minute, m.namedGroup('part'), written: bare != null);
    // 今天的这一刻已经过去，说不准是哪天。
    return at == null || !at.deadline.isAfter(now) ? null : made(m, due: at);
  }
  return null;
}

DateTime? _dayOf(RegExpMatch m, DateTime today) {
  if (m.namedGroup('near') case final near?) {
    return addDays(today, switch (near) {
      '明天' || '明日' || '明晚' => 1,
      '后天' => 2,
      '大后天' => 3,
      _ => 0,
    });
  }
  if (m.namedGroup('week') case final week?) {
    final n = '一二三四五六'.indexOf(week);
    final day = addDays(mondayOf(today), n < 0 ? 6 : n);
    return switch (m.namedGroup('which')) {
      '下' => addDays(day, 7),
      null => day.isBefore(today) ? addDays(day, 7) : day,
      _ => day.isBefore(today) ? null : day,
    };
  }
  final month = _number(m.namedGroup('month')), date = _number(m.namedGroup('date'));
  if (month == null || date == null) return null;
  for (final year in [today.year, today.year + 1]) {
    final day = DateTime(year, month, date);
    if (day.month != month || day.day != date) return null;
    if (!day.isBefore(today)) return day;
  }
  return null;
}

/// [written] 是写成 15:00 这样的，照字面算。
TodoDue? _at(DateTime day, int? hour, int? minute, String? part, {required bool written}) {
  if (hour == null || minute == null || hour > 24 || minute > 59) return null;
  final h = switch (part) {
    '凌晨' || '早上' || '上午' => hour,
    // 「晚上12点」是当天结束。
    '晚上' || '晚' when hour == 12 => 24,
    '中午' => hour < 11 ? hour + 12 : hour,
    '下午' || '傍晚' || '晚上' || '晚' => hour < 12 ? hour + 12 : hour,
    // 不说上午下午的「3点」，说的是下午。
    _ => !written && hour >= 1 && hour <= 6 ? hour + 12 : hour,
  };
  if (h == 24) return minute == 0 ? TodoDue.day(day) : null;
  return TodoDue.at(DateTime(day.year, day.month, day.day, h, minute));
}
