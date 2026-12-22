/// 日程与待办的统一模型：汇总的地方（今天页、提醒、系统日历、小组件、Remi、迷你应用）
/// 读的一件事。
///
/// 两种事分开建模，放在同一张列表里：[AgendaEvent] 有起止，到点自己就过去了；
/// [AgendaTodo] 要做完才算完，过了截止也还在。
///
/// 学校系统的数据始终以学校为准，这里只是算出来的一层，不另存一份；各系统自己的页面
/// （预约、考试）仍用原来的模型。
library;

/// 一件事从哪里来。用字符串不用枚举：来源会一个个加进来。
abstract final class AgendaSource {
  static const courses = 'courses';
  static const calendar = 'calendar';
  static const personal = 'personal';
}

sealed class AgendaItem {
  const AgendaItem({required this.id, required this.title, required this.source, this.course});

  /// 稳定的编号：同一件事改了教室或截止，编号不变。
  final String id;
  final String title;

  /// 见 [AgendaSource]。
  final String source;

  /// 关联的课，写门户日程里的班级名（如「网络与通信01」）。与课无关的为 null。
  final String? course;
}

/// 日程：课、校历、预约、考试这类有起止的事。时刻都是学校当地时间，不带时区。
class AgendaEvent extends AgendaItem {
  const AgendaEvent({
    required super.id,
    required super.title,
    required super.source,
    required this.start,
    required this.end,
    super.course,
    this.place,
    this.allDay = false,
  });

  final DateTime start;
  final DateTime end;

  /// 没有地点时为 null。
  final String? place;
  final bool allDay;
}

/// 待办：要自己动手、有做完的那一刻的事。
class AgendaTodo extends AgendaItem {
  const AgendaTodo({
    required super.id,
    required super.title,
    required super.source,
    this.due = const NoDue(),
    this.doneAt,
    this.quote,
    super.course,
  });

  final TodoDue due;

  /// 什么时候做完的，没做完为 null。
  final DateTime? doneAt;

  /// 这件事出自哪句原文（群消息、邮件、通知）。
  final String? quote;

  bool get done => doneAt != null;
}

/// 一件待办什么时候截止。
sealed class TodoDue {
  const TodoDue();

  /// 按 [events]（从 [from] 那天起的日程）算出截止的那一刻；没有截止为 null。
  DateTime? resolve(Iterable<AgendaEvent> events, {required DateTime from});
}

/// 没有截止。
class NoDue extends TodoDue {
  const NoDue();

  @override
  DateTime? resolve(Iterable<AgendaEvent> events, {required DateTime from}) => null;
}

/// 只说了哪一天：那天结束前都算没过。
class DueDay extends TodoDue {
  const DueDay(this.day);

  final DateTime day;

  @override
  DateTime resolve(Iterable<AgendaEvent> events, {required DateTime from}) =>
      DateTime(day.year, day.month, day.day + 1);
}

/// 有具体时刻。
class DueAt extends TodoDue {
  const DueAt(this.at);

  final DateTime at;

  @override
  DateTime resolve(Iterable<AgendaEvent> events, {required DateTime from}) => at;
}

/// 「下次课前」：[course] 在 [after] 之后的第一节课开始时。
///
/// 记的是「哪门课、从什么时候起算」，不是某一节课的编号：那节课调走或停了，截止跟着
/// 挪到实际的下一节。
class DueNextClass extends TodoDue {
  const DueNextClass({required this.course, required this.after, required this.last});

  /// 班级名，见 [AgendaItem.course]。
  final String course;
  final DateTime after;

  /// 上次算出来的时刻。手上的日程不包含那一段（那节课早就上过了、还没取到）时用它。
  final DateTime last;

  @override
  DateTime resolve(Iterable<AgendaEvent> events, {required DateTime from}) {
    // 那节课在手上这段日程之前，已经上过了：再往后找会错当成下一节。
    if (last.isBefore(from)) return last;
    DateTime? first;
    for (final e in events) {
      if (e.course != course || e.allDay || !e.start.isAfter(after)) continue;
      if (first == null || e.start.isBefore(first)) first = e.start;
    }
    return first ?? last;
  }
}
