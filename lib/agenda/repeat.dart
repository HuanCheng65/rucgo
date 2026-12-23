/// 用户自己添加的重复日程与重复待办。
///
/// 两种的做法不同：
/// - [EventSeries] 是**算出来的**：规则加例外，按要看的日期展开。每一次以原定日期为编号，
///   改了时间编号不变。
/// - [TodoSeries] 是**往前走的**：同一时刻只有一件没做完的，做完或跳过才有下一件。
///
/// 这里只有纯计算，不取数、不存盘。日期一律是当天零点，时刻是北京时间，与 `agenda.dart` 相同。
library;

DateTime dateOf(DateTime t) => DateTime(t.year, t.month, t.day);

DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// 相差几天。用 UTC 算，免得手机所在时区有夏令时的时候差一小时。
int daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

DateTime mondayOf(DateTime d) => addDays(d, 1 - d.weekday);

/// 哪些日子有。同一天至多一次：一天两次的写成两个系列，这样日期就能当编号。
sealed class Repeat {
  const Repeat();

  bool hits(DateTime day);

  /// 同一条规则，从 [day] 起算。隔几天、隔几周的轮次不变，[day] 比原来的起点早也一样。
  Repeat from(DateTime day);

  /// 选的日子换成 [day] 以后的规则：每周只有一天的换成那天，每月的换成那一日，其余不变。
  Repeat movedTo(DateTime day) => from(day);

  /// 从 [from]（含）起第一次是哪天。到 [until]、两年之内都没有就是 null。
  DateTime? firstHit(DateTime from, {DateTime? until}) {
    // 最稀的规则是每月一次，两年足够。
    final last = until ?? addDays(from, 731);
    for (var d = from; !d.isAfter(last); d = addDays(d, 1)) {
      if (hits(d)) return d;
    }
    return null;
  }

  /// 从 [day] 起的一年里，哪些日子有是不是都一样。起点不同、轮次相同的算一样。
  bool sameAs(Repeat other, DateTime day) {
    final (a, b) = (from(day), other.from(day));
    return Iterable<int>.generate(366).every((i) => a.hits(addDays(day, i)) == b.hits(addDays(day, i)));
  }
}

/// 每 [every] 天，从 [start] 数起。
class DailyRepeat extends Repeat {
  const DailyRepeat({required this.start, this.every = 1}) : assert(every > 0);

  final DateTime start;
  final int every;

  @override
  bool hits(DateTime day) {
    final n = daysBetween(start, day);
    return n >= 0 && n % every == 0;
  }

  @override
  DailyRepeat from(DateTime day) => DailyRepeat(start: addDays(day, daysBetween(day, start) % every), every: every);
}

/// 每 [every] 周的 [weekdays]（1 是星期一）。隔周从 [start] 所在的那一周数起，所以中途改
/// 标题、改地点不会让单双周颠倒。
class WeeklyRepeat extends Repeat {
  const WeeklyRepeat({required this.start, required this.weekdays, this.every = 1}) : assert(every > 0);

  final DateTime start;
  final Set<int> weekdays;
  final int every;

  @override
  bool hits(DateTime day) =>
      !day.isBefore(start) &&
      weekdays.contains(day.weekday) &&
      daysBetween(mondayOf(start), mondayOf(day)) ~/ 7 % every == 0;

  @override
  WeeklyRepeat from(DateTime day) {
    final monday = mondayOf(day);
    final weeks = daysBetween(monday, mondayOf(start)) ~/ 7 % every;
    return WeeklyRepeat(start: weeks == 0 ? day : addDays(monday, 7 * weeks), weekdays: weekdays, every: every);
  }

  @override
  WeeklyRepeat movedTo(DateTime day) => weekdays.length > 1
      ? from(day)
      : WeeklyRepeat(start: start, weekdays: {day.weekday}, every: every).from(day);
}

/// 学期里的第几周，如「第 3 到 16 周的单周」。单双周直接写成周次的集合。
///
/// [firstMonday] 是添加时那个学期第一周的星期一，存在规则里：以后取不到校历也算得出来，
/// 换了学期也不会跟着跑到新学期去。
class TermWeeksRepeat extends Repeat {
  const TermWeeksRepeat({required this.firstMonday, required this.weeks, required this.weekdays});

  final DateTime firstMonday;
  final Set<int> weeks;
  final Set<int> weekdays;

  @override
  bool hits(DateTime day) {
    final n = daysBetween(firstMonday, day);
    return n >= 0 && weekdays.contains(day.weekday) && weeks.contains(n ~/ 7 + 1);
  }

  @override
  TermWeeksRepeat from(DateTime day) => this;
}

/// 每月 [day] 日。没有这一天的月份放在月底。
class MonthlyRepeat extends Repeat {
  const MonthlyRepeat({required this.start, required this.day}) : assert(day >= 1 && day <= 31);

  final DateTime start;
  final int day;

  @override
  bool hits(DateTime d) {
    final last = DateTime(d.year, d.month + 1, 0).day;
    return !d.isBefore(start) && d.day == (day > last ? last : day);
  }

  @override
  MonthlyRepeat from(DateTime day) => MonthlyRepeat(start: day, day: this.day);

  @override
  MonthlyRepeat movedTo(DateTime day) => MonthlyRepeat(start: day, day: day.day);
}

/// 一次日程的内容。[clock] 是从零点起的时长；全天的为 null。
class EventContent {
  const EventContent({required this.title, this.place, this.clock, this.length = const Duration(hours: 1)});

  final String title;
  final String? place;
  final Duration? clock;

  /// 多长。可以跨过零点；全天的按天算。
  final Duration length;

  EventContent patched(EventPatch p) => EventContent(
        title: p.title ?? title,
        place: p.place ?? place,
        clock: p.clock ?? clock,
        length: p.length ?? length,
      );
}

/// 只写改了的那几样，没改的继续跟着系列走。
class EventPatch {
  const EventPatch({this.title, this.place, this.clock, this.length});

  final String? title;
  final String? place;
  final Duration? clock;
  final Duration? length;

  EventPatch merged(EventPatch over) => EventPatch(
        title: over.title ?? title,
        place: over.place ?? place,
        clock: over.clock ?? clock,
        length: over.length ?? length,
      );

  /// [later] 里改过的几样不再由这里说了算。
  EventPatch without(EventPatch later) => EventPatch(
        title: later.title == null ? title : null,
        place: later.place == null ? place : null,
        clock: later.clock == null ? clock : null,
        length: later.length == null ? length : null,
      );
}

/// 单独改过的一次。
sealed class SeriesException {
  const SeriesException();
}

/// 这一次取消。
class Cancelled extends SeriesException {
  const Cancelled();
}

/// 这一次改了：[day] 是改到哪天，没改日子为 null。用户动过的一次，放假也照常。
class Changed extends SeriesException {
  const Changed({this.day, this.patch = const EventPatch()});

  final DateTime? day;
  final EventPatch patch;
}

/// 从 [from] 起按 [repeat] 重复、内容是 [content] 的一段。
class Segment {
  const Segment({required this.from, required this.repeat, required this.content, this.skipHolidays = false});

  final DateTime from;
  final Repeat repeat;
  final EventContent content;

  /// 校历放假的日子跳过。
  final bool skipHolidays;
}

/// 展开出来的一次。
class Occurrence {
  const Occurrence({required this.id, required this.original, required this.start, required this.end, required this.content});

  final String id;

  /// 原定是哪一天。与 [start] 不在同一天就是改过日子。
  final DateTime original;
  final DateTime start;
  final DateTime end;
  final EventContent content;
}

/// 改哪几次。
enum EditScope { one, following, all }

/// 一个重复的日程。不可变，每次修改得到新的一份，旧的那份就是撤销要用的。
///
/// 「此次及以后」不拆成两个系列，而是在 [segments] 里加一段：编号还是同一个，关联到这个
/// 系列的待办不会断在中间。
class EventSeries {
  EventSeries({
    required this.id,
    required List<Segment> segments,
    this.until,
    this.exceptions = const {},
  }) : segments = List.unmodifiable(segments) {
    if (segments.isEmpty) throw ArgumentError('重复日程至少要有一段');
    for (var i = 1; i < segments.length; i++) {
      if (!segments[i].from.isAfter(segments[i - 1].from)) throw ArgumentError('各段要按日期先后');
    }
  }

  final String id;
  final List<Segment> segments;

  /// 最后一天（含）。一直重复的为 null。「共 8 次」在添加时换算成日期。
  final DateTime? until;

  /// 键是原定日期。
  final Map<DateTime, SeriesException> exceptions;

  String idOf(DateTime original) => '$id/${original.year}-${_two(original.month)}-${_two(original.day)}';

  static String _two(int n) => '$n'.padLeft(2, '0');

  Segment? _segmentAt(DateTime day) {
    Segment? at;
    for (final s in segments) {
      if (s.from.isAfter(day)) break;
      at = s;
    }
    return at;
  }

  /// 规则上 [day] 有没有一次，不看例外与放假。
  bool scheduled(DateTime day) =>
      (until == null || !day.isAfter(until!)) && (_segmentAt(day)?.repeat.hits(day) ?? false);

  Occurrence? _at(DateTime original, Set<DateTime> holidays) {
    if (!scheduled(original)) return null;
    final segment = _segmentAt(original)!;
    final base = segment.content;
    switch (exceptions[original]) {
      case Cancelled():
        return null;
      case Changed(:final day, :final patch):
        return _build(original, day ?? original, base.patched(patch));
      case null:
        if (segment.skipHolidays && holidays.contains(original)) return null;
        return _build(original, original, base);
    }
  }

  Occurrence _build(DateTime original, DateTime day, EventContent c) {
    final clock = c.clock ?? Duration.zero;
    final start = DateTime(day.year, day.month, day.day, 0, clock.inMinutes);
    return Occurrence(
      id: idOf(original),
      original: original,
      start: start,
      end: DateTime(start.year, start.month, start.day, start.hour, start.minute + c.length.inMinutes),
      content: c,
    );
  }

  /// [from] 到 [to]（含）这几天里的每一次，按开始时刻排。[holidays] 是校历上放假的日子。
  ///
  /// 改过日子的按改后的日子算：原定在外面、改进来的要有，原定在里面、改出去的不要。前一天
  /// 跨过零点、还没结束的也算在内。
  List<Occurrence> between(DateTime from, DateTime to, {Set<DateTime> holidays = const {}}) {
    var longest = Duration.zero;
    for (final s in segments) {
      if (s.content.length > longest) longest = s.content.length;
    }
    for (final e in exceptions.values) {
      if (e is Changed && (e.patch.length ?? Duration.zero) > longest) longest = e.patch.length!;
    }
    final back = longest.inDays + 1;
    final days = <DateTime>{
      for (var d = addDays(from, -back); !d.isAfter(to); d = addDays(d, 1)) d,
      for (final MapEntry(:key, :value) in exceptions.entries)
        if (value is Changed && value.day != null) key,
    };
    final end = addDays(to, 1);
    return [
      for (final d in days)
        if (_at(d, holidays) case final o? when o.start.isBefore(end) && (o.end.isAfter(from) || !o.start.isBefore(from))) o,
    ]..sort((a, b) => a.start.compareTo(b.start));
  }

  EventSeries _with({List<Segment>? segments, DateTime? until, Map<DateTime, SeriesException>? exceptions}) => EventSeries(
        id: id,
        segments: segments ?? this.segments,
        until: until ?? this.until,
        exceptions: exceptions ?? this.exceptions,
      );

  /// 原定 [original] 的那一次现在是什么样，不看放假。取消了的是 null。
  Occurrence? occurrence(DateTime original) => _at(original, const {});

  /// 管着 [original] 那一次的一段。
  Segment segmentOf(DateTime original) {
    _need(original);
    return _segmentAt(original)!;
  }

  void _need(DateTime original) {
    if (!scheduled(original)) throw ArgumentError('$id 在 $original 没有这一次');
  }

  /// 取消、改时间、恢复某一次。[exception] 为 null 是恢复成系列的样子。
  EventSeries withOne(DateTime original, SeriesException? exception) {
    _need(original);
    final next = {...exceptions}..remove(original);
    if (exception != null) next[original] = exception;
    return _with(exceptions: next);
  }

  /// 改内容。[scope] 为 one 时只改 [original] 那一次。
  ///
  /// 改「以后」与「全部」时，之前单独改过的那几次里，这回改到的几样跟着新的走，没改到的留着。
  EventSeries edit(DateTime original, EventPatch patch, EditScope scope) {
    _need(original);
    if (scope == EditScope.one) {
      final old = exceptions[original];
      return withOne(
        original,
        old is Changed ? Changed(day: old.day, patch: old.patch.merged(patch)) : Changed(patch: patch),
      );
    }
    final from = scope == EditScope.all ? segments.first.from : original;
    Segment patched(Segment s) => Segment(
        from: s.from, repeat: s.repeat, content: s.content.patched(patch), skipHolidays: s.skipHolidays);
    final at = _segmentAt(from)!;
    return _with(
      segments: [
        for (final s in segments)
          if (s.from.isBefore(from)) s,
        // 规则照旧（连同从哪一周数起），只是从这天起换内容。
        Segment(from: from, repeat: at.repeat, content: at.content.patched(patch), skipHolidays: at.skipHolidays),
        for (final s in segments)
          if (s.from.isAfter(from)) patched(s),
      ],
      exceptions: {
        for (final MapEntry(:key, :value) in exceptions.entries)
          key: value is Changed && !key.isBefore(from) ? Changed(day: value.day, patch: value.patch.without(patch)) : value,
      },
    );
  }

  /// 换重复规则。[scope] 为 following 时只从 [original] 那一次起生效，过去的不重排；为 all 时
  /// 整个系列都照新的排。[day] 是这一次挪到了哪天。[skipHolidays] 不给就照旧。
  ///
  /// 新规则里仍有的日子，单独改过的留着；没有了的去掉，[dropped] 是去掉了哪几次。新规则
  /// 到 [until] 一次也没有时返回 null。
  ({EventSeries series, List<DateTime> dropped})? reschedule(DateTime original, Repeat repeat,
      {DateTime? until, DateTime? day, bool? skipHolidays, EditScope scope = EditScope.following}) {
    _need(original);
    if (scope == EditScope.one) throw ArgumentError('一次没有重复规则');
    final start = segments.first.from;
    final moved = day ?? original;
    var from = scope == EditScope.all ? start : original;
    if (moved.isBefore(from)) from = moved;
    final rule = repeat.from(scope == EditScope.all ? from : moved);
    final first = rule.firstHit(from, until: until);
    if (first == null) return null;
    final old = _segmentAt(original)!;
    final next = EventSeries(
      id: id,
      segments: [
        for (final s in segments)
          if (s.from.isBefore(from)) s,
        Segment(
          // 前面没有别的段时从真有的那一天起，删到第一次才认得出是整个删掉。
          from: from.isAfter(start) ? from : first,
          repeat: rule,
          content: old.content,
          skipHolidays: skipHolidays ?? old.skipHolidays,
        ),
      ],
      until: until,
    );
    final kept = <DateTime, SeriesException>{};
    final dropped = <DateTime>[];
    for (final MapEntry(:key, :value) in exceptions.entries) {
      if (next.scheduled(key)) {
        kept[key] = value;
      } else if (value is Changed) {
        dropped.add(key);
      }
    }
    return (series: next._with(exceptions: kept), dropped: dropped..sort());
  }

  /// 删除 [original] 及以后。没有剩下的返回 null，整个系列一起删。
  EventSeries? endBefore(DateTime original) {
    _need(original);
    final last = addDays(original, -1);
    if (last.isBefore(segments.first.from)) return null;
    return _with(
      segments: [
        for (final s in segments)
          if (!s.from.isAfter(last)) s,
      ],
      until: last,
      exceptions: {
        for (final e in exceptions.entries)
          if (!e.key.isAfter(last)) e.key: e.value,
      },
    );
  }
}

/// 重复待办的下一次怎么定。
sealed class TodoRepeat {
  const TodoRepeat();
}

/// 按日期，如每周日。
class ByCalendar extends TodoRepeat {
  const ByCalendar(this.repeat, {this.until, this.clock});

  final Repeat repeat;
  final DateTime? until;

  /// 几点前，从零点起。只说了哪天的为 null。
  final Duration? clock;
}

/// 做完以后再过几天，如换床单。
class AfterDone extends TodoRepeat {
  const AfterDone(this.days) : assert(days > 0);

  final int days;
}

/// 跟着一门课或一串日程，每次开始前。[target] 是它的编号。
class BeforeEach extends TodoRepeat {
  const BeforeEach(this.target);

  final String target;
}

/// 了结了的一次：做完的，或跳过的（[done] 为 false）。[due] 是当时的截止，那时还没定为 null。
class Settled {
  const Settled({
    required this.number,
    required this.title,
    required this.after,
    required this.due,
    required this.at,
    required this.done,
  });

  final int number;

  /// 当时叫什么。之后改了名字，做完的不跟着改。
  final String title;

  /// 当时的 [TodoSeries.after]，取消完成时要还原。
  final DateTime after;
  final DateTime? due;
  final DateTime at;
  final bool done;
}

/// 一个重复的待办：眼下这一件，加上了结过的。不可变，旧的那份就是撤销要用的。
///
/// 编号用第几件，不用日期：跟着课走的，课一调日期就变，而眼下这一件还是同一件。
class TodoSeries {
  const TodoSeries({
    required this.id,
    required this.repeat,
    required this.after,
    this.due,
    this.ended = false,
    this.number = 1,
    this.history = const [],
    this.once,
  });

  final String id;
  final TodoRepeat repeat;

  /// 眼下这一件从这一刻之后找截止。
  final DateTime after;

  /// 眼下这一件的截止：按天的是那天零点，跟着日程的是开始的时刻。还没有定（下学期的课表
  /// 没出来）为 null，这一件仍然在。
  final DateTime? due;

  /// 过了最后一天，不再有下一件。
  final bool ended;
  final int number;
  final List<Settled> history;

  /// 眼下这一件单独改过几点前（改成只写哪天的，里面是 null），下一件仍照规则。没改过为 null。
  final ({Duration? clock})? once;

  /// 眼下这一件的编号，结束了为 null。
  String? get openId => ended ? null : '$id/$number';

  /// 跟着日程走的，按最新的 [starts] 重算截止：课调走了跟着变。已经过了的不再变。
  TodoSeries refreshed(DateTime now, Iterable<DateTime> starts) {
    final d = due;
    if (repeat is! BeforeEach || ended || (d != null && !d.isAfter(now))) return this;
    // 没取到就留着上次算出来的。
    return _copy(due: _firstAfter(starts, after) ?? d);
  }

  /// 了结眼下这一件，换成下一件。[now] 是此刻，[starts] 是 [BeforeEach] 那一串已知的开始时刻。
  ///
  /// 下一件的截止在这一件之后，并且还没过：拖了三周才做完，不会接着冒出三件过期的。
  TodoSeries settle(DateTime now, {String title = '', bool done = true, Iterable<DateTime> starts = const []}) {
    if (ended) throw StateError('$id 已经结束');
    final current = due ?? after;
    final settled = [...history, Settled(number: number, title: title, after: after, due: due, at: now, done: done)];
    TodoSeries next(DateTime? due, DateTime after, {bool ended = false}) => TodoSeries(
          id: id, repeat: repeat, after: after, due: due, ended: ended, number: number + 1, history: settled);
    switch (repeat) {
      case ByCalendar(:final repeat, :final until, :final clock):
        // 今天的那个钟点已经过了，就从明天找起。
        final today = dateOf(now);
        final from = clock != null && !today.add(clock).isAfter(now) ? addDays(today, 1) : today;
        var d = addDays(current, 1);
        if (d.isBefore(from)) d = from;
        final hit = repeat.firstHit(d, until: until);
        return hit == null ? next(null, current, ended: true) : next(hit, current);
      case AfterDone(:final days):
        return next(addDays(dateOf(now), days), now);
      case BeforeEach():
        final after = current.isAfter(now) ? current : now;
        return next(_firstAfter(starts, after), after);
    }
  }

  /// 取消最近一次了结：回到那一件，已经出现的下一件随之收回。
  TodoSeries reopened() {
    if (history.isEmpty) throw StateError('$id 没有了结过');
    final last = history.last;
    return TodoSeries(
      id: id,
      repeat: repeat,
      after: last.after,
      due: last.due,
      number: last.number,
      history: history.sublist(0, history.length - 1),
    );
  }

  /// 只把眼下这一件挪到 [day] 的 [clock] 前，之后的从它往后算，几点前仍照规则。
  TodoSeries moved(DateTime? day, {Duration? clock}) => TodoSeries(
      id: id, repeat: repeat, after: after, due: day, ended: ended, number: number, history: history, once: (clock: clock));

  /// 不再有下一件，只留做完过的。[id] 是另存成一份时的编号。
  TodoSeries stopped({String? id}) => TodoSeries(
      id: id ?? this.id, repeat: repeat, after: after, ended: true, number: number, history: history);

  static DateTime? _firstAfter(Iterable<DateTime> starts, DateTime after) {
    DateTime? first;
    for (final s in starts) {
      if (s.isAfter(after) && (first == null || s.isBefore(first))) first = s;
    }
    return first;
  }

  TodoSeries _copy({required DateTime? due}) => TodoSeries(
      id: id, repeat: repeat, after: after, due: due, ended: ended, number: number, history: history, once: once);
}
