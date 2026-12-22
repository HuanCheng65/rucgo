/// 日程中心（my.ruc.edu.cn 的 `#/schedule`）。
///
/// 这是新版数智人大自己的日历，把三样东西并在一处：
///
/// - **课表**（分类 -2）：由研究生／本科教务同步过来，一节课一条，带教室与教师。
/// - **校历**（分类 -5）：学期开始、放假、调课通知这类整天的事。
/// - **我的日历**（分类 0）：用户自己加的日程。
///
/// 与本应用自己的课表页不冲突，两者回答的不是同一个问题：课表页回答「这学期每周
/// 长什么样」，日程回答「今天要做什么」。**调课只在这里看得见**——课表那边的周次
/// 位图是排课时定死的，学校把某个周日定成「上星期二的课」时，位图不会变，校历里
/// 会多出一条。
library;

/// 一条日程。
class ScheduleEvent {
  const ScheduleEvent({
    required this.title,
    required this.location,
    required this.note,
    required this.category,
    required this.categoryId,
    required this.from,
    required this.to,
  });

  final String title;

  /// 地点。课表同步过来的那些是教室，校历与个人日程通常是空的。
  final String location;

  /// 服务端给的说明。课表那边是一句拼好的话，形如
  /// 「课程:网络与通信01;上课时间：星期1 第7～9节;老师:鄂金龙」。
  final String note;

  /// 分类名，如「课表」「校历」「我的日历」。
  final String category;

  /// 课表那一类的 [categoryId]。
  static const courseCategory = -2;

  /// 分类标识：0 我的日历、-2 课表、-5 校历。
  final int categoryId;

  /// 这一天里的起止时刻。
  ///
  /// **跨天的事按天切开**：一条八月三十一日到九月六日的校历，在这七天里各出现
  /// 一次，每次的起止都落在当天。要看整段跨到哪天得读 `timeUnit`，而日视图不需要。
  final DateTime from;
  final DateTime to;

  /// 是不是整天的事。
  ///
  /// **接口没有这个标记，这是看出来的**：整天的事一律 00:00 到 23:59，有具体时刻
  /// 的事（课）不会正好是这个区间。真出现一节 00:00 到 23:59 的课，它显示成「全天」
  /// 也没说错。
  bool get allDay =>
      from.hour == 0 &&
      from.minute == 0 &&
      to.hour == 23 &&
      to.minute == 59;

  factory ScheduleEvent.fromJson(Map<String, dynamic> json) {
    final schedule = json['schedule'];
    if (schedule is! Map<String, dynamic>) {
      throw FormatException('日程条目的 schedule 是 ${schedule.runtimeType}，不是对象');
    }
    final category = schedule['cateGory'];

    return ScheduleEvent(
      title: _text(schedule['title']),
      location: _text(schedule['location']),
      note: _text(schedule['content']),
      category: category is Map ? _text(category['name']) : '',
      categoryId: category is Map ? (category['id'] as int? ?? 0) : 0,
      from: _moment(json['beginTime'], 'beginTime'),
      to: _moment(json['endTime'], 'endTime'),
    );
  }
}

/// 一天的日程。没有事的那天也在，是一份空清单。
class ScheduleDay {
  const ScheduleDay({required this.day, required this.events});

  final DateTime day;
  final List<ScheduleEvent> events;

  /// **没有事的那天根本没有 `events` 这个键**，不是空数组。这是唯一一处「取不到
  /// 就当成空」，因为那正是它的意思——那天确实没有事。别的字段一律不这样处理。
  ///
  /// 同一层还有 `teachingWeek`、`isHoliday`、`holidayName` 三个字段，名字看着正是
  /// 想要的东西，**但服务端从不填**：实测开学周与国庆假期那几天，取值一律是 0、
  /// false、空串。教学周仍然只能自己推，见 [Timetable.firstMonday]。
  factory ScheduleDay.fromJson(Map<String, dynamic> json) {
    final at = _moment(json['day'], 'day');
    final events = [
      for (final event in _list(json['events'] ?? const [], 'events'))
        ScheduleEvent.fromJson(event),
    ];
    // 整天的事排在前面，其余按开始时刻。服务端给的次序不作数。
    events.sort((a, b) => a.allDay != b.allDay
        ? (a.allDay ? -1 : 1)
        : a.from.compareTo(b.from));

    return ScheduleDay(day: DateTime(at.year, at.month, at.day), events: events);
  }
}

/// 解析日程接口的返回。
///
/// **顶层就是数组，没有信封。**门户其余接口都裹着 `{result, resultCode}`，唯独
/// 这个模块直接给数组——按信封去解会得到「响应体不是对象」，看起来像认证出了问题。
List<ScheduleDay> parseSchedule(List<dynamic> body) {
  return [
    for (final day in body)
      if (day is Map<String, dynamic>)
        ScheduleDay.fromJson(day)
      else
        throw FormatException('日程里有一天是 ${day.runtimeType}，不是对象'),
  ];
}

/// 校历那一类日程，按天归拢。
///
/// 校历上写的是**这一天与别的日子不一样**：放假、调课、考试周、学期开始。课表那边
/// 的周次位图是排课时定死的，这些都不在里面——十月一日的表上照样排着星期四的课，
/// 而九月二十日那个星期日的表上什么都没有，校历里却写着「上星期二的课」。
///
/// **只标出来，不替用户改课表。**哪一节真的停、调过去的到底是哪几节，两处数据都
/// 没有说；照着标题去猜是在编造服务端没给的东西。
class CalendarNotes {
  const CalendarNotes(this._byDay);

  const CalendarNotes.empty() : _byDay = const {};

  /// 分类 -5 就是校历，见 [ScheduleEvent.categoryId]。
  static const category = -5;

  final Map<DateTime, List<String>> _byDay;

  factory CalendarNotes.from(List<ScheduleDay> days) {
    final byDay = <DateTime, List<String>>{};
    for (final day in days) {
      for (final event in day.events) {
        if (event.categoryId != category) continue;
        if (event.title.isEmpty) {
          // 没有标题的校历条目标不出任何东西。真出现说明这一类的形状变了，要看见。
          throw FormatException('${day.day} 有一条没有标题的校历');
        }
        (byDay[day.day] ??= []).add(event.title);
      }
    }
    return CalendarNotes(byDay);
  }

  /// [day] 这天的校历备注，没有就是空的。
  List<String> on(DateTime day) =>
      _byDay[DateTime(day.year, day.month, day.day)] ?? const [];

  bool get isEmpty => _byDay.isEmpty;

  /// 用刚取到的 [days] 换掉这几天的备注，别的日子不变。
  CalendarNotes updatedWith(List<ScheduleDay> days) {
    final fresh = {for (final d in days) d.day};
    return CalendarNotes({
      for (final e in _byDay.entries)
        if (!fresh.contains(e.key)) e.key: e.value,
      ...CalendarNotes.from(days)._byDay,
    });
  }
}

List<Map<String, dynamic>> _list(Object? value, String field) {
  if (value is! List) {
    throw FormatException('$field 是 ${value.runtimeType}，不是数组');
  }
  return [
    for (final item in value)
      if (item is Map<String, dynamic>)
        item
      else
        throw FormatException('$field 里有一项是 ${item.runtimeType}，不是对象'),
  ];
}

String _text(Object? value) => value == null ? '' : '$value'.trim();

/// 把 `2026-09-07 14:00:00` 读成本地时刻。
DateTime _moment(Object? value, String field) {
  final text = _text(value);
  final at = DateTime.tryParse(text.replaceFirst(' ', 'T'));
  if (at == null) {
    throw FormatException('$field 的「$text」不是可解析的时刻');
  }
  return at;
}
