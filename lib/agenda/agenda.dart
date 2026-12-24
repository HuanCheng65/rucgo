/// 日程与待办的统一模型：汇总的地方（日程页、待办页、今天页、提醒、小组件、Remi、迷你
/// 应用）读的一件事。
///
/// 只有两种：[AgendaEvent] 有时间，到点自己就过去了；[AgendaTodo] 要做完才算完，过了
/// 截止也还在。
///
/// 按写法又分两类：学校系统**算出来的**，只读，来源说没有就没有，不另存一份；**存在本机
/// 的**（见 `book.dart`），用户、Remi 添加，能改能勾选。各系统自己的页面（预约、考试）
/// 仍用原来的模型。
///
/// 时刻一律是北京时间，不带时区。显示名在界面层查表，这里只有标识。
library;

/// 一件事从哪里来。用字符串不用枚举：来源会一个个加进来。
abstract final class AgendaSource {
  static const courses = 'courses';
  static const calendar = 'calendar';

  /// 门户「我的日历」里用户自己加的。
  static const portal = 'portal';
  static const exams = 'exams';
  static const bookings = 'bookings';
  static const evaluation = 'evaluation';
  static const fees = 'fees';
  static const repair = 'repair';

  /// 要交的材料，见 `handin/handin.dart`。
  static const handin = 'handin';

  /// 信息学院课程平台的作业，见 `systems/obe/obe.dart`。
  static const obe = 'obe';

  /// 存在本机的，见 `book.dart`。
  static const personal = 'personal';

  /// 迷你应用列进来的，来源是它的 `app:编号`。
  static bool isApp(String source) => source.startsWith('app:');
}

/// 关联到什么。只写在一侧：日程下面有哪些待办是反查出来的，见 [todosAbout]。
class AgendaLink {
  const AgendaLink({required this.to, required this.title});

  /// 对方的编号：一条日程、一件待办、一个重复的系列，或者一门课（[courseId]）。
  final String to;

  /// 关联时的名字。对方后来没有了，仍显示得出来。
  final String title;

  @override
  bool operator ==(Object other) => other is AgendaLink && other.to == to && other.title == title;

  @override
  int get hashCode => Object.hash(to, title);
}

/// 一门课的编号，用班级名（如「网络与通信01」）。门户日程里只有它，本科课表也没有另外的
/// 编号，用它各处才对得上。
String courseId(String className) => 'course:$className';

/// 详情里照着显示的一行。[label] 是标识（`teacher`、`seat`……），界面查表；只供显示，程序要
/// 用的数据去各自的系统里取。
typedef AgendaDetail = ({String label, String value});

/// 现在能对它做什么。界面按它决定有没有勾选圈，不按来源猜。
enum AgendaCan { complete, edit, remove, hide }

sealed class AgendaItem {
  const AgendaItem({
    required this.id,
    required this.title,
    required this.source,
    this.about = const [],
    this.open,
    this.openId,
    this.details = const [],
    this.can = const {},
    this.repeats = false,
    this.change,
  });

  /// 稳定的编号：同一件事改了教室、时间、标题，编号不变；新的一轮用新编号。对使用方是
  /// 不透明的，不要拆开来读。
  final String id;
  final String title;

  /// 见 [AgendaSource]。
  final String source;
  final List<AgendaLink> about;

  /// 点开去哪个功能，写功能登记处的编号（`ui/services/features.dart`）。没有为 null。
  final String? open;

  /// 点开到 [open] 里的哪一项，由那个功能自己认。没有为 null，只打开那个功能。
  final String? openId;
  final List<AgendaDetail> details;
  final Set<AgendaCan> can;

  /// 是重复的一件里的一次。
  final bool repeats;

  /// 被迷你应用改过才有。存着的始终是改之前的，要编辑它时用那一份。
  final AppChange? change;
}

/// 迷你应用 [app]（`app:编号`）改了一条日程或一件待办，[before] 是改之前的。
typedef AppChange = ({String app, AgendaItem before});

/// 日程是哪一种，决定样式。
enum EventKind { course, exam, booking, activity, visitor, calendar, other }

/// 有时间的事。
class AgendaEvent extends AgendaItem {
  const AgendaEvent({
    required super.id,
    required super.title,
    required super.source,
    required this.kind,
    required this.start,
    required this.end,
    super.about,
    super.open,
    super.openId,
    super.details,
    super.can,
    super.repeats,
    super.change,
    this.allDay = false,
    this.endKnown = true,
    this.place,
    this.series,
    this.original,
    this.tentative = false,
    this.busy = true,
  });

  final EventKind kind;

  /// 起止。全天的是第一天零点到最后一天的后一天零点。
  final DateTime start;
  final DateTime end;
  final bool allDay;

  /// 为 false 时来源只给了开始（考试），[end] 是预留到几点：照样占着时间，界面上不写出来。
  final bool endKnown;

  /// 没有地点时为 null。
  final String? place;

  /// 属于哪一串：一门课的每一节、一个重复日程的每一次，各是一条，这一项相同。
  final String? series;

  /// 重复日程里这一次原定哪一天，别的为 null。
  final DateTime? original;

  /// 还没定下来（预约在审批）。
  final bool tentative;

  /// 这段时间人被占着。校历、持续好几天的活动不是。
  final bool busy;

  /// 与 [day] 这一天有没有重叠。
  bool on(DateTime day) {
    final next = DateTime(day.year, day.month, day.day + 1);
    return start.isBefore(next) && (end.isAfter(day) || start == day);
  }
}

/// 一件待办出自哪里：邮件、粘贴的文字、截图、通知。
class TodoOrigin {
  const TodoOrigin({required this.kind, this.id, this.quote, this.from, this.sameAs});

  /// `mail`、`text`、`image`、`notice`。以后会增加，不认识的当成只有原文。
  final String kind;

  /// 对方那里的编号，如「邮箱/邮件编号」。移除过的不会再被加回来，靠的是它。
  final String? id;

  /// 原文里与这件事有关的话，逐字的，要求写了几句就有几句。
  final String? quote;
  final String? from;

  /// 与哪一条说的是同一件事（学校系统的待办）。那一条在的时候只显示那一条。
  final String? sameAs;
}

/// 要做完的事。
class AgendaTodo extends AgendaItem {
  const AgendaTodo({
    required super.id,
    required super.title,
    required super.source,
    super.about,
    super.open,
    super.openId,
    super.details,
    super.can,
    super.repeats,
    super.change,
    this.due,
    this.doneAt,
    this.note,
    this.origin,
    this.lapsed = false,
  });

  /// 没有截止为 null。
  final TodoDue? due;

  /// 什么时候做完的，没做完为 null。
  final DateTime? doneAt;

  /// 用户自己的备注。
  final String? note;
  final TodoOrigin? origin;

  /// 截止了，来源却说不准交没交（小组作业由组员交，平台不记）。留着等用户说清，排在最后，
  /// 不用强调色，也不算紧急。
  final bool lapsed;

  bool get done => doneAt != null;

  AgendaTodo withDue(TodoDue? due) => AgendaTodo(
        id: id,
        title: title,
        source: source,
        about: about,
        open: open,
        openId: openId,
        details: details,
        can: can,
        repeats: repeats,
        change: change,
        due: due,
        doneAt: doneAt,
        note: note,
        origin: origin,
        lapsed: lapsed,
      );
}

/// 截止跟着别的事走：[to] 在 [after] 之后第一次开始，再提前 [lead]。
///
/// [to] 是一门课就找下一节，是重复日程的系列就找下一次，是一条日程就用它自己的开始。记的
/// 是「哪门课、从什么时候起算」，不是某一节课：那节课调走或停了，截止跟着挪到实际的
/// 下一节。
class DueAnchor {
  const DueAnchor({required this.to, required this.after, this.lead = Duration.zero});

  final String to;
  final DateTime after;
  final Duration lead;

  bool matches(AgendaEvent e) => e.id == to || e.series == to;
}

/// 一件待办什么时候截止。只有两种写法：某一天，或某个时刻；[anchor] 说明这个时刻是怎么
/// 来的。只看 [day] 与 [at] 的地方不需要懂它。
class TodoDue {
  const TodoDue.day(DateTime this.day)
      : at = null,
        anchor = null,
        estimated = false;

  const TodoDue.at(DateTime this.at, {this.anchor, this.estimated = false}) : day = null;

  /// 只说了哪一天：那天结束前都不算过。
  final DateTime? day;
  final DateTime? at;
  final DueAnchor? anchor;

  /// [anchor] 这次没能重新算，[at] 是上次的。
  final bool estimated;

  /// 过了这一刻就是逾期。
  DateTime get deadline => at ?? DateTime(day!.year, day!.month, day!.day + 1);

  /// 截止在哪一天。
  DateTime get date => day ?? DateTime(at!.year, at!.month, at!.day);

  /// 照 [events] 重算跟着别的事走的截止。
  ///
  /// 那一刻已经过去的就固定下来，不会跳到下一周。[events] 里找不到就留着上次算的，标上
  /// [estimated]。
  TodoDue resolved(Iterable<AgendaEvent> events, {required DateTime now}) {
    final anchor = this.anchor;
    if (anchor == null || !at!.isAfter(now)) return this;
    final next = anchored(anchor, events);
    return next ?? TodoDue.at(at!, anchor: anchor, estimated: true);
  }

  /// 按 [anchor] 从 [events] 里算。找不到为 null。
  static TodoDue? anchored(DueAnchor anchor, Iterable<AgendaEvent> events) {
    DateTime? first;
    for (final e in events) {
      if (!anchor.matches(e) || e.allDay || !e.start.isAfter(anchor.after)) continue;
      if (first == null || e.start.isBefore(first)) first = e.start;
    }
    return first == null ? null : TodoDue.at(first.subtract(anchor.lead), anchor: anchor);
  }
}

/// [events] 里叫 [name] 的那门课。同一门课分几个班（讲授与上机）时取先上的那个，没有为 null。
AgendaLink? findCourse(String name, Iterable<AgendaEvent> events) {
  AgendaEvent? first;
  for (final e in events) {
    if (e.kind != EventKind.course || e.series == null || e.title != name) continue;
    if (first == null || e.start.isBefore(first.start)) first = e;
  }
  return first == null ? null : AgendaLink(to: first.series!, title: first.title);
}

/// [event] 下面的待办：关联到它、它所在的那一串，以及它自己关联的东西（考试关联的那门课
/// 的待办不算，方向是反的）。
List<AgendaTodo> todosOf(AgendaEvent event, Iterable<AgendaTodo> todos) => [
      for (final t in todos)
        if (t.about.any((l) => l.to == event.id || l.to == event.series)) t,
    ];

/// 关联到 [to]（一门课）的待办，多走一步：关联到这门课的考试的也算，不再往下传。
List<AgendaTodo> todosAbout(String to, Iterable<AgendaTodo> todos, Iterable<AgendaEvent> events) {
  final through = {
    to,
    for (final e in events)
      if (e.about.any((l) => l.to == to)) e.id,
  };
  return [
    for (final t in todos)
      if (t.about.any((l) => through.contains(l.to))) t,
  ];
}

/// 一个来源现在怎么样。界面靠它分清「没有安排」和「没取到」。
enum SourceStatus { loading, ready, failed }

class SourceState {
  const SourceState({required this.source, required this.status, this.error, this.unreadable = const []});

  final String source;
  final SourceStatus status;
  final Object? error;

  /// 读不懂、没能放进来的几条，写原文。考试时间读不懂时不编一个时间，列在这里。
  final List<String> unreadable;
}
