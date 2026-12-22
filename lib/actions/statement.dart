/// 「要做什么」：办理一件事之前说给人看、说给 Remi 的核对模型看的，是同一份内容。
///
/// 由操作自己按学校此刻的情况写成，不用应用或模型的说法。
library;

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

String _two(int n) => n.toString().padLeft(2, '0');
String _clock(Duration d) => '${_two(d.inHours)}:${_two(d.inMinutes % 60)}';

/// 一项内容里的日子与时刻：给人看的写「12月23日 周三 14:00–16:00」，给模型的带年份。
class When {
  /// 一天里的一段。
  const When(this.date, this.from, this.to) : days = null;

  /// 一整天，或几天。
  const When.days(List<DateTime> this.days) : date = null, from = null, to = null;

  /// 从一个时刻起，到同一天的另一个时刻或另一天。
  factory When.span(DateTime begin, DateTime end) {
    final day = DateTime(begin.year, begin.month, begin.day);
    // 跨天的，结束时刻超过 24 小时。
    return When(day, begin.difference(day), end.difference(day));
  }

  final DateTime? date;
  final Duration? from;
  final Duration? to;
  final List<DateTime>? days;

  static String _day(DateTime d, {required bool model}) => model
      ? '${d.year}-${_two(d.month)}-${_two(d.day)}（${_weekdays[d.weekday - 1]}）'
      : '${d.month}月${d.day}日 ${_weekdays[d.weekday - 1]}';

  String _write({required bool model}) {
    if (days case final days?) return [for (final d in days) _day(d, model: model)].join('、');
    final date = this.date!, from = this.from!, to = this.to!;
    final gap = model ? '' : ' ';
    const oneDay = Duration(days: 1);
    if (to <= oneDay) return '${_day(date, model: model)}$gap${_clock(from)}${model ? '-' : '–'}${_clock(to)}';
    final last = DateTime(date.year, date.month, date.day + to.inDays);
    return '${_day(date, model: model)}$gap${_clock(from)} ${model ? '至' : '–'} '
        '${_day(last, model: model)}$gap${_clock(to - oneDay * to.inDays)}';
  }

  /// 给人看的写法。
  String get text => _write(model: false);

  /// 给模型看的写法。
  String get iso => _write(model: true);
}

class ActionStatement {
  const ActionStatement(this.what, {this.details = const [], this.effect});

  /// 要办的是哪一件：「预约 图书馆 · B301」。
  final String what;

  /// 其余要看清的，一项一条：文字或 [When]。
  final List<Object> details;

  /// 办了以后会怎样：「取消后该时段释放，不能恢复」。
  final String? effect;

  /// 确认卡上的写法，一项一行。
  String get card => [what, for (final d in details) d is When ? d.text : '$d', ?effect].join('\n');

  /// 写给核对模型的一句。
  String get line {
    final parts = [for (final d in details) d is When ? d.iso : '$d'];
    // 有一项自己带逗号的（一位访客的几样信息），各项之间改用分号。
    final text = parts.any((p) => p.contains('，')) ? '$what：${parts.join('；')}' : [what, ...parts].join('，');
    return effect == null ? text : '$text（$effect）';
  }
}

/// 手机号、证件号只露末四位。
String tailOf(String value) => value.length <= 4 ? value : '尾号 ${value.substring(value.length - 4)}';

/// 长文字截断。
String clipText(String text, [int max = 200]) {
  final t = text.trim();
  return t.length <= max ? t : '${t.substring(0, max)}…';
}
