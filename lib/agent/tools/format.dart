/// 工具结果里日期与时刻的写法。结果是给模型读的，一律用同一种写法，免得它混淆。
library;

String two(int n) => n.toString().padLeft(2, '0');

/// `2026-11-30`
String ymd(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';

/// `14:30`
String hm(DateTime d) => '${two(d.hour)}:${two(d.minute)}';

/// 距零点的时长写成 `14:30`。
String clockOf(Duration d) => '${two(d.inHours)}:${two(d.inMinutes % 60)}';

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// `周一`
String weekdayName(DateTime d) => _weekdays[d.weekday - 1];

DateTime dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

/// 从 [from] 到 [to]（含）的每一天。
Iterable<DateTime> daysBetween(DateTime from, DateTime to) sync* {
  for (var d = dayOf(from); !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1)) {
    yield d;
  }
}

/// 一段文字太长时截断，给模型的摘要用。
String clip(String text, int max) => text.length <= max ? text : '${text.substring(0, max)}…';

/// 卡片上给人看的日子：「12月3日 周四」（设计规范第七章的写法），不是给模型的 [ymd]。
String cardDay(DateTime d) => '${d.month}月${d.day}日 ${weekdayName(d)}';

/// 卡片上给人看的一段时间：「12月3日 周四 14:00–16:00」，跨天的两头都写日子。
String cardSpan(DateTime from, DateTime to) {
  final sameDay = from.year == to.year && from.month == to.month && from.day == to.day;
  return sameDay ? '${cardDay(from)} ${hm(from)}–${hm(to)}' : '${cardDay(from)} ${hm(from)} – ${cardDay(to)} ${hm(to)}';
}
