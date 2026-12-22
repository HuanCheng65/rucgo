/// 研究生课表（yjs2，金智 gsapp 的 wdkbapp 模块）。
///
/// 一份课表由三段拼起来，缺一不可：
///
/// - `rwList` **教学任务**：一门课一行，带课程名、班级名、任课教师、开课单位。
///   有的任务没有任何排课（如免修免考的语言基础），它仍是一条真实的选课记录。
/// - `jgList` **排课结果**：「星期几 + 第几节」一行，带教室与**周次位图**。一门课
///   连上三节就有三行，要自己合并成一块。
/// - `jcfaList` **节次方案**：第几节对应几点到几点。
///
/// 两边靠 `BJDM`（班级代码）相连。
///
/// **周次是位图，不是那句中文。**每行都有 `PKSJDD`／`ZCMC` 这样的现成句子
/// （「1-16周 星期一[7-9节]立德807」），但那是给人看的；`ZCBH` 是一串三十位的
/// `0`／`1`，第几位就是第几教学周。解析句子迟早要面对「1-3,5-8周」「单周」这类
/// 写法，而位图把它们本来就表达清楚了。
library;

/// 一个学年学期。
class Term {
  const Term({required this.code, required this.name});

  /// `XNXQDM`，形如 `20261`。取课表要用它。
  final String code;

  /// 形如「2026-2027学年 第一学期」。
  final String name;

  factory Term.fromJson(Map<String, dynamic> json) => Term(
        code: gsappText(json['XNXQDM']),
        name: gsappText(json['XNXQDM_DISPLAY']),
      );
}

/// 一个节次：第几节，几点到几点。
class Period {
  const Period({
    required this.index,
    required this.name,
    required this.from,
    required this.to,
  });

  /// 第几节，1 起算。排课行里的 `KSJCDM`／`JSJCDM` 就是这个编号。
  final int index;

  /// 服务端给的名字，如「第1节」。
  final String name;

  /// 从零点起算的起止时刻。
  final Duration from;
  final Duration to;

  factory Period.fromJson(Map<String, dynamic> json) => Period(
        index: gsappInt(json['DM'], 'DM'),
        name: gsappText(json['MC']),
        from: _clock(json['KSSJ'], 'KSSJ'),
        to: _clock(json['JSSJ'], 'JSSJ'),
      );
}

/// 把 `800`、`1046` 这样的整数读成时刻。
///
/// 读不出来直接抛，不给默认值：时刻错一位，人就会在错误的时间去上课。
Duration _clock(Object? value, String field) {
  final raw = gsappInt(value, field);
  final hour = raw ~/ 100;
  final minute = raw % 100;
  if (hour > 23 || minute > 59) {
    throw FormatException('$field 的「$raw」不是 HHmm 形式的时刻');
  }
  return Duration(hours: hour, minutes: minute);
}

/// 一门课的一次固定安排：星期几、第几节到第几节、在哪间教室、哪几周有。
///
/// 服务端一节一行，这里已经把连堂的几节并成一块，见 [mergeMeetings]。
class Meeting {
  const Meeting({
    required this.classCode,
    required this.weekday,
    required this.fromPeriod,
    required this.toPeriod,
    required this.room,
    required this.roomCode,
    required this.weeksLabel,
    required this.weeks,
    required this.planCode,
  });

  /// `BJDM`，与 [CourseTask.classCode] 相连。
  final String classCode;

  /// 星期几，1 是星期一、7 是星期日。
  final int weekday;

  /// 第几节到第几节，含两端。
  final int fromPeriod;
  final int toPeriod;

  /// 教室名与教室代码。
  final String room;
  final String roomCode;

  /// 服务端给的周次写法，如「1-16」「1-4,6-16」，不带「周」。只用来显示，各段之间
  /// 的标点与「周」字由界面按语言加。
  final String weeksLabel;

  /// `ZCBH`：一位一周的位图，`1` 表示那一周有课。判断用它，不要解析 [weeksLabel]。
  final String weeks;

  /// `JCFADM`，指向 [Timetable.periodPlans] 里的一套节次方案。
  ///
  /// **不要写死 `01`。**研究生这边目前只有「1学时上课节次」一套，但字段既然分了
  /// 出来就说明可以有第二套，而两套的第 7 节不是同一个时刻。
  final String planCode;

  /// 第 [week] 周（1 起算）有没有这节课。
  bool inWeek(int week) =>
      week >= 1 && week <= weeks.length && weeks[week - 1] == '1';

  /// 位图里第一个有课的周，1 起算。一周都没有时为 null。
  int? get firstWeek {
    final at = weeks.indexOf('1');
    return at < 0 ? null : at + 1;
  }

  factory Meeting.fromJson(Map<String, dynamic> json) => Meeting(
        classCode: gsappText(json['BJDM']),
        weekday: gsappInt(json['XQ'], 'XQ'),
        fromPeriod: gsappInt(json['KSJCDM'], 'KSJCDM'),
        toPeriod: gsappInt(json['JSJCDM'], 'JSJCDM'),
        room: gsappText(json['JASMC']),
        roomCode: gsappText(json['JASDM']),
        weeksLabel: _weeksLabel(gsappText(json['ZCMC'])),
        weeks: gsappText(json['ZCBH']),
        planCode: gsappText(json['JCFADM']),
      );
}

/// `ZCMC` 自带「周」（「1-16周」），本科教务的 `pkzc` 不带（「1-16」）。在这里去掉，
/// 两边的 [Meeting.weeksLabel] 就是同一种写法。
///
/// 只认见过的写法：若干段「起-止」或单周，以半角逗号分隔，末尾一个「周」。单双周
/// 之类没见过的写法直接抛出，不去猜它怎么拼进界面里那句话。
String _weeksLabel(String zcmc) {
  final match = RegExp(r'^(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)周$').firstMatch(zcmc);
  if (match == null) throw FormatException('周次 ZCMC「$zcmc」不是「1-16周」这样的写法');
  return match.group(1)!;
}

/// 把服务端逐节给出的排课行合并成连堂的块。
///
/// **分组的键里不能有教师姓名。**同一门课的四行，教师栏分别是「张当,路克利,庄佳萍」
/// 与「路克利,张当,庄佳萍」——同一批人，次序不同。拿它当键，一块连堂课会被拆成三
/// 块。教师取教学任务那一行的 `RKJS`，那里只有一份。
List<Meeting> mergeMeetings(List<Map<String, dynamic>> rows) {
  final groups = <String, List<Meeting>>{};
  for (final row in rows) {
    final meeting = Meeting.fromJson(row);
    final key = [
      meeting.classCode,
      meeting.weekday,
      meeting.weeks,
      meeting.roomCode,
      meeting.room,
      meeting.planCode,
    ].join('\u0000');
    (groups[key] ??= []).add(meeting);
  }

  final merged = <Meeting>[];
  for (final group in groups.values) {
    group.sort((a, b) => a.fromPeriod.compareTo(b.fromPeriod));
    var block = group.first;
    for (final next in group.skip(1)) {
      // 只并真正相邻的：第 3 节接第 4 节是连堂，第 4 节接第 7 节是上午与下午
      // 两场，并起来就成了一块横跨午休的假课。
      if (next.fromPeriod <= block.toPeriod + 1) {
        block = Meeting(
          classCode: block.classCode,
          weekday: block.weekday,
          fromPeriod: block.fromPeriod,
          toPeriod: next.toPeriod > block.toPeriod ? next.toPeriod : block.toPeriod,
          room: block.room,
          roomCode: block.roomCode,
          weeksLabel: block.weeksLabel,
          weeks: block.weeks,
          planCode: block.planCode,
        );
        continue;
      }
      merged.add(block);
      block = next;
    }
    merged.add(block);
  }

  merged.sort((a, b) => a.weekday != b.weekday
      ? a.weekday.compareTo(b.weekday)
      : a.fromPeriod.compareTo(b.fromPeriod));
  return merged;
}

/// 一条教学任务，也就是学生眼里的「一门课」。
class CourseTask {
  const CourseTask({
    required this.classCode,
    required this.courseCode,
    required this.courseName,
    required this.className,
    required this.teachers,
    required this.department,
    required this.campus,
    required this.mode,
    required this.placement,
    required this.firstDay,
    required this.remark,
  });

  /// `BJDM`，与 [Meeting.classCode] 相连。
  final String classCode;

  final String courseCode;
  final String courseName;

  /// 班级名，如「网络与通信01」。与课程名的区别是它带班号，同一门课可能开好几班。
  final String className;

  /// `RKJS`，如「张当,路克利,庄佳萍[辅讲]」。原样保留，不拆：辅讲的标注在括号里，
  /// 拆开就得决定怎么处置它，而那是显示层的事。
  final String teachers;

  final String department;
  final String campus;

  /// 上课方式，如「讲授」「其他教学」。
  final String mode;

  /// 服务端拼好的上课时间地点，如「1-16周 星期一[7-9节]立德807」。**没有排课的
  /// 任务这里是空的**，那不是数据缺失，是这门课确实不上课。
  final String placement;

  /// 首次上课日期。推算教学周对应的日期要用它，见 [Timetable.firstMonday]。
  final DateTime? firstDay;

  /// 选课备注，通常写着哪些院系可选。
  final String remark;

  /// 有没有排课。免修免考一类的任务没有。
  bool get scheduled => placement.isNotEmpty;

  factory CourseTask.fromJson(Map<String, dynamic> json) => CourseTask(
        classCode: gsappText(json['BJDM']),
        courseCode: gsappText(json['KCDM']),
        courseName: gsappText(json['KCMC']),
        className: gsappText(json['BJMC']),
        teachers: gsappText(json['RKJS']),
        department: gsappText(json['KKDWMC']),
        campus: gsappText(json['XQMC']),
        mode: gsappText(json['SKFSMC']),
        placement: gsappText(json['PKSJDD']),
        firstDay: gsappDay(json['SCSKRQ']),
        remark: gsappText(json['XKBZ']),
      );
}

/// 一个学期的整份课表。
class Timetable {
  /// [firstMonday] 由数据源给出时直接用（本科教务的校历里就有）；不给就按研究生
  /// 系统的办法从各门课的首次上课日期推，见 [_deriveFirstMonday]。
  Timetable({
    required this.term,
    required this.courses,
    required this.meetings,
    required this.periodPlans,
    DateTime? firstMonday,
  })  : weekCount = meetings.fold(0, (n, m) => m.weeks.length > n ? m.weeks.length : n),
        firstMonday = firstMonday ?? _deriveFirstMonday(courses, meetings) {
    _checkJoins(courses, meetings, periodPlans);
  }

  /// 装配时就把三段之间的连接查一遍。
  ///
  /// **这些错必须在取数的时候抛，不能留到画的时候。**取数抛出的异常由界面收成一张
  /// 写着原因的卡片；而画到一半抛出来的异常，在正式包里只是一块灰色方块，一个字
  /// 都不说——那恰好把「响亮地失败」变成了最安静的一种失败。
  static void _checkJoins(
    List<CourseTask> courses,
    List<Meeting> meetings,
    Map<String, List<Period>> periodPlans,
  ) {
    final plans = <String>{};
    for (final meeting in meetings) {
      if (!periodPlans.containsKey(meeting.planCode)) {
        throw FormatException('排课引用了节次方案 ${meeting.planCode}，'
            '但方案里只有 ${periodPlans.keys.toList()}');
      }
      if (!courses.any((course) => course.classCode == meeting.classCode)) {
        throw FormatException('排课的班级 ${meeting.classCode} 不在教学任务里');
      }
      plans.add(meeting.planCode);
    }

    // 一份课表只能落在一根时间轴上：两套方案里的「第 7 节」不是同一个时刻，画在
    // 同一张表的同一行上就是错的。没见过这种学期，真出现要先看清楚再决定怎么画。
    if (plans.length > 1) {
      throw FormatException('这学期的排课用了 ${plans.length} 套节次方案 $plans，'
          '同一行在不同方案里不是同一个时刻，一张表画不下');
    }
  }

  final Term term;

  /// 本学期的全部教学任务，含没有排课的那些。
  final List<CourseTask> courses;

  /// 全部排课块，已按星期与节次排序。
  final List<Meeting> meetings;

  /// 节次方案，键是 `JCFADM`。
  final Map<String, List<Period>> periodPlans;

  /// 位图有多少位，也就是这学期最多排到第几周。
  final int weekCount;

  /// 第一教学周的星期一。推算不出来时为 null，见 [_deriveFirstMonday]。
  final DateTime? firstMonday;

  /// 最后一个教学周的星期日，第一周从 [monday] 起。整学期的校历取到这一天。
  DateTime lastSunday(DateTime monday) => DateTime(monday.year, monday.month, monday.day + weekCount * 7 - 1);

  /// [meeting] 用的那套节次。
  ///
  /// 取不到就抛：没有节次就说不出这块课几点开始，画出来的格子会落在错误的行上。
  List<Period> periodsOf(Meeting meeting) =>
      periodPlans[meeting.planCode] ??
      (throw FormatException('排课引用了节次方案 ${meeting.planCode}，'
          '但方案里只有 ${periodPlans.keys.toList()}'));

  /// [course] 的全部排课块。
  List<Meeting> meetingsOf(CourseTask course) => [
        for (final meeting in meetings)
          if (meeting.classCode == course.classCode) meeting,
      ];

  /// [meeting] 属于哪条教学任务。
  CourseTask courseOf(Meeting meeting) => courses.firstWhere(
        (course) => course.classCode == meeting.classCode,
        orElse: () => throw FormatException(
            '排课的班级 ${meeting.classCode} 不在教学任务里'),
      );

  /// 第 [week] 周星期 [weekday] 的课。
  List<Meeting> on({required int week, required int weekday}) => [
        for (final meeting in meetings)
          if (meeting.weekday == weekday && meeting.inWeek(week)) meeting,
      ];

  /// [day] 是第几教学周。学期之外为 null。
  int? weekOf(DateTime day) {
    final monday = firstMonday;
    if (monday == null) return null;
    final days =
        DateTime(day.year, day.month, day.day).difference(monday).inDays;
    if (days < 0) return null;
    final week = days ~/ 7 + 1;
    return week <= weekCount ? week : null;
  }

  /// 第 [week] 周星期 [weekday] 是哪一天。推不出第一周时为 null。
  DateTime? dayOf({required int week, required int weekday}) {
    final monday = firstMonday;
    if (monday == null) return null;
    return monday.add(Duration(days: (week - 1) * 7 + weekday - 1));
  }

  /// 推算第一教学周的星期一。
  ///
  /// **服务端没有给这个日期，这是本客户端自己推的。**接口只给「第几周」的位图，
  /// 学校那个网页也只显示星期一到星期日、不显示日期，所以没有现成答案可抄。
  ///
  /// 依据是每条教学任务的首次上课日期：它必然等于「第一教学周的星期一」加上该
  /// 任务最早那一次课的偏移，而偏移由位图和星期几算得出来。每门有排课的课各推一
  /// 次，**结果必须一致；不一致就抛**——推断的前提在那种情况下已经不成立，取其中
  /// 一个凑合只会让整张表整周地错位，而错位的表看起来完全正常。
  static DateTime? _deriveFirstMonday(
    List<CourseTask> courses,
    List<Meeting> meetings,
  ) {
    final byClass = <String, List<Meeting>>{};
    for (final meeting in meetings) {
      (byClass[meeting.classCode] ??= []).add(meeting);
    }

    DateTime? agreed;
    String? agreedBy;
    for (final course in courses) {
      final firstDay = course.firstDay;
      final own = byClass[course.classCode];
      if (firstDay == null || own == null) continue;

      int? offset;
      for (final meeting in own) {
        final week = meeting.firstWeek;
        if (week == null) continue;
        final days = (week - 1) * 7 + meeting.weekday - 1;
        if (offset == null || days < offset) offset = days;
      }
      if (offset == null) continue;

      final candidate = firstDay.subtract(Duration(days: offset));
      if (agreed == null) {
        agreed = candidate;
        agreedBy = course.className;
        continue;
      }
      if (candidate != agreed) {
        throw StateError('推不出第一教学周的星期一：'
            '「$agreedBy」推出 ${_ymd(agreed)}，'
            '「${course.className}」推出 ${_ymd(candidate)}');
      }
    }
    return agreed;
  }

  /// 从 `loadXskbData` 的返回装配整份课表。
  factory Timetable.fromJson(Map<String, dynamic> body, Term term) {
    final plans = <String, List<Period>>{};
    for (final plan in gsappList(body['jcfaList'], 'jcfaList')) {
      final periods = [
        for (final period in gsappList(plan['skjcList'], 'skjcList'))
          Period.fromJson(period),
      ]..sort((a, b) => a.index.compareTo(b.index));
      plans[gsappText(plan['DM'])] = periods;
    }

    return Timetable(
      term: term,
      courses: [
        for (final row in gsappList(body['rwList'], 'rwList'))
          CourseTask.fromJson(row),
      ],
      meetings: mergeMeetings(gsappList(body['jgList'], 'jgList')),
      periodPlans: plans,
    );
  }
}

String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

// ---------------------------------------------------------------------------
// 信封与字段
// ---------------------------------------------------------------------------

/// 解析课表接口的信封。
///
/// **成功是整数 `1`。**同一套系统里 [gsappRows] 那类接口的成功是字符串 `"0"`，
/// 两者既不同值也不同类型。合成一个「通用」判据，必然有一边被判错。
Map<String, dynamic> timetableBody(Map<String, dynamic> body) {
  final code = body['code'];
  if (code != 1) {
    throw FormatException('课表接口返回 code=$code（${code.runtimeType}），预期整数 1');
  }
  return body;
}

/// 解析金智分页接口的信封，取出 [module] 那一段的 `rows`。
List<Map<String, dynamic>> gsappRows(Map<String, dynamic> body, String module) {
  final code = body['code'];
  if ('$code' != '0') {
    throw FormatException('$module 返回 code=$code，预期 0');
  }
  final datas = body['datas'];
  if (datas is! Map) {
    throw FormatException('$module 的 datas 是 ${datas.runtimeType}，不是对象');
  }
  final section = datas[module];
  if (section is! Map) {
    throw FormatException('$module 的返回里没有 $module 这一段');
  }
  return gsappList(section['rows'], '$module.rows');
}

/// 取一个数组字段。不是数组就抛，不当成空。
List<Map<String, dynamic>> gsappList(Object? value, String field) {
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

/// 取一个文本字段。null 与 `"null"` 都读成空串，两端空白去掉。
///
/// 金智这边空值有两种写法：字段本身是 null，或者字符串就是 `"null"`。后者出现在
/// 拼接过的字段上。
String gsappText(Object? value) {
  if (value == null) return '';
  final text = '$value'.trim();
  return text == 'null' ? '' : text;
}

/// 取一个整数字段。这套系统同一个字段有时给数字、有时给字符串。
int gsappInt(Object? value, String field) {
  if (value is int) return value;
  final parsed = int.tryParse(gsappText(value));
  if (parsed == null) {
    throw FormatException('$field 的「$value」不是整数');
  }
  return parsed;
}

/// 取一个 `yyyy-MM-dd` 的日期字段。空值给 null，格式不对则抛。
DateTime? gsappDay(Object? value) {
  final text = gsappText(value);
  if (text.isEmpty) return null;
  final day = DateTime.tryParse(text);
  if (day == null) {
    throw FormatException('「$text」不是 yyyy-MM-dd 形式的日期');
  }
  return DateTime(day.year, day.month, day.day);
}
