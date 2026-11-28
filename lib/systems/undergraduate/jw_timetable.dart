import '../graduate/timetable.dart';

/// 本科教务（强智 Njw2017）的课表，装配成与研究生系统同一种 [Timetable]。
///
/// 来源是「学生课表」页（`student-course-list`，资源码 XSMH0701）的几个接口：
/// `searchPkgl002List` 给作息时间，`searchOneXskbList` 给整学期的排课，`findNoKb`
/// 给没有排课的课，`findWeekCalendarList` 给校历（第一周从哪天开始）。字段含义照
/// 那一页的前端读出来。

/// 本科这套的节次方案只有一套，给它一个固定的键。
const jwPlan = 'jw';

/// 学期清单，新的在前。
///
/// 教务的清单列着建校以来的八十多个学期，还夹着寒暑假。只留这个学生在读期间的：
/// 入学那年（`rxnf`）起，到学制（`xz_name`，年）结束为止，且不晚于当前学期；寒假、
/// 暑假不列。清单本身按服务端的次序（新的在前）保留。
///
/// 返回学期，以及当前学期的代码（在读期间才有，毕业了就是 null）。
(List<Term>, String?) parseJwTerms(
    Map<String, dynamic> dictionary, Map<String, dynamic> user) {
  if (dictionary['errorCode'] != 'success' || user['errorCode'] != 'success') {
    throw FormatException('学期清单返回 ${dictionary['errorCode']}，'
        '学生信息返回 ${user['errorCode']}');
  }
  final rows = ((dictionary['data'] as Map?)?['JwPublicXnxq'] as List?)
      ?.cast<Map<String, dynamic>>();
  if (rows == null) throw const FormatException('学期清单里没有 JwPublicXnxq');
  final info = (user['data'] as Map?)?['xsInfo'] as Map?;
  final enrolled = int.tryParse('${info?['rxnf']}');
  final years = int.tryParse('${info?['xz_name']}');
  if (enrolled == null || years == null) {
    throw FormatException('学生信息里没有入学年份或学制：${info?['rxnf']}、${info?['xz_name']}');
  }

  // 学期代码形如 2025-2026-1：学年开始的那一年，再一个序号。
  int startYear(String code) => int.parse(code.substring(0, 4));
  final current = rows.where((r) => r['sfdqxqcode'] == '1').firstOrNull;
  final currentCode = current?['id'] as String?;

  bool notAfterCurrent(String code) =>
      current == null || code.compareTo(currentCode!) <= 0;

  final terms = [
    for (final row in rows)
      if ('${row['name']}' case final name
          when !name.contains('寒假') && !name.contains('暑假'))
        if ('${row['id']}' case final code
            when startYear(code) >= enrolled &&
                startYear(code) < enrolled + years &&
                notAfterCurrent(code))
          Term(code: code, name: name),
  ];
  final inRange = terms.any((t) => t.code == currentCode);
  return (terms, inRange ? currentCode : null);
}

/// 打开课表时先显示哪个学期：在读就是当前学期；毕业了就是最后一个春季或秋季学期
/// ——最后那个小学期多半没有课，先显示一张空表没有意义。
Term defaultJwTerm(List<Term> terms, String? current) {
  if (terms.isEmpty) throw StateError('没有可选的学期');
  if (current != null) {
    return terms.firstWhere((t) => t.code == current,
        orElse: () => throw StateError('当前学期 $current 不在清单里'));
  }
  return terms.firstWhere(
      (t) => t.name.contains('春季') || t.name.contains('秋季'),
      orElse: () => terms.first);
}

/// 作息时间：每个大节给起止时刻与它包含的小节（如「第一大节 08:00–09:30，第 1、2
/// 节」）。课表按小节编号，所以要拆成小节。
///
/// **小节的起止是按大节均分推出来的**，教务只给大节的时刻。一个大节两小节时各占
/// 一半（08:00–08:45、08:45–09:30）。这只影响表上「此刻」那条线落在哪里；课块本身
/// 总是整大节的，起止与大节一致。
List<Period> parseJwPeriods(Map<String, dynamic> body) {
  if (body['errorCode'] != 'success') {
    throw FormatException('作息时间返回 errorCode=${body['errorCode']}');
  }
  final modes = (body['data'] as List).cast<Map<String, dynamic>>();
  if (modes.length != 1) {
    throw FormatException('这学期有 ${modes.length} 套作息时间，一张表画不下');
  }
  Duration clock(Object? text) {
    final parts = '$text'.split(':');
    if (parts.length != 2) throw FormatException('时刻「$text」不是 HH:mm');
    return Duration(hours: int.parse(parts[0]), minutes: int.parse(parts[1]));
  }

  final periods = <Period>[];
  for (final big in (modes.single['pkgl00201List'] as List).cast<Map<String, dynamic>>()) {
    final smalls = '${big['jczy01501ids']}'.split(',').map(int.parse).toList();
    final from = clock(big['djkssj']);
    final to = clock(big['djjssj']);
    final step = (to - from) ~/ smalls.length;
    for (final (i, index) in smalls.indexed) {
      periods.add(Period(
        index: index,
        name: '$index',
        from: from + step * i,
        to: i == smalls.length - 1 ? to : from + step * (i + 1),
      ));
    }
  }
  return periods..sort((a, b) => a.index.compareTo(b.index));
}

/// 作息时间那一套的标识。取整学期排课时要带上。
String jwModeId(Map<String, dynamic> body) =>
    '${((body['data'] as List).single as Map)['id']}';

/// 校历：第一周的星期一，以及这学期有几周。
///
/// `jxzllist` 每天一行，`zc` 周次、`xq` 星期、`rq` 毫秒时间戳（北京时间零点）。
(DateTime, int) parseJwCalendar(Map<String, dynamic> body) {
  if (body['errorCode'] != 'success') {
    throw FormatException('校历返回 errorCode=${body['errorCode']}');
  }
  final data = body['data'] as Map;
  final days = (data['jxzllist'] as List).cast<Map<String, dynamic>>();
  final monday = days.firstWhere((d) => d['zc'] == 1 && '${d['xq']}' == '1',
      orElse: () => throw const FormatException('校历里没有第一周的星期一'));
  final at = DateTime.fromMillisecondsSinceEpoch(monday['rq'] as int, isUtc: true)
      .add(const Duration(hours: 8));
  final weeks = (data['weeklist'] as List).length;
  return (DateTime(at.year, at.month, at.day), weeks);
}

/// 把整学期的排课与没排课的课装配成 [Timetable]。
///
/// 一行排课是一个时段：`pksj` 是「星期 + 起节 + 止节」（`20910` = 星期二第 9–10
/// 节），`pkzcmx` 是全部上课周次（`1,2,3,4,6,…`），`pkzc` 是给人看的写法
/// （`1-4,6-16`）。课程以教学班（`ktmc_name`，如「并行计算01班」）为单位。
///
/// `pkztcode` 只见过 `1`（上课）；网页把 `8` 画成一个「M」标记而不是课，这里也不
/// 当课。别的取值没见过，抛出。
Timetable buildJwTimetable(
  Term term, {
  required Map<String, dynamic> arrangements,
  required Map<String, dynamic> unscheduled,
  required List<Period> periods,
  required DateTime firstMonday,
  required int weekCount,
}) {
  for (final (name, body) in [('排课', arrangements), ('未排课', unscheduled)]) {
    if (body['errorCode'] != 'success') {
      throw FormatException('$name返回 errorCode=${body['errorCode']}');
    }
  }
  String text(Object? value) => value == null ? '' : '$value'.trim();

  final courses = <String, CourseTask>{};
  final meetings = <Meeting>[];
  for (final row in (arrangements['data'] as List).cast<Map<String, dynamic>>()) {
    final state = '${row['pkztcode']}';
    if (state == '8') continue;
    if (state != '1') throw FormatException('排课状态 pkztcode=$state 没见过');

    final slot = '${row['pksj']}';
    if (!RegExp(r'^[1-7]\d{4}$').hasMatch(slot)) {
      throw FormatException('排课时段 pksj「$slot」不是「星期+起节+止节」');
    }
    final weeks = {
      for (final w in '${row['pkzcmx']}'.split(',')) int.parse(w),
    };
    final klass = text(row['ktmc_name']);
    meetings.add(Meeting(
      classCode: klass,
      weekday: int.parse(slot[0]),
      fromPeriod: int.parse(slot.substring(1, 3)),
      toPeriod: int.parse(slot.substring(3, 5)),
      room: text(row['js_name']),
      roomCode: '',
      weeksLabel: text(row['pkzc']),
      weeks: [for (var w = 1; w <= weekCount; w++) weeks.contains(w) ? '1' : '0']
          .join(),
      planCode: jwPlan,
    ));
    courses[klass] ??= CourseTask(
      classCode: klass,
      courseCode: text(row['kcbh']),
      courseName: text(row['kc_name']),
      className: klass,
      teachers: text(row['teachernames']).isNotEmpty
          ? text(row['teachernames'])
          : text(row['skls_name']),
      department: text(row['kkdw_name']),
      campus: text(row['xq_name']),
      mode: '',
      placement: '',
      firstDay: null,
      remark: '',
    );
  }
  // 实践类的课没有时段，网页单列一栏「实践类课堂」。
  for (final row in (unscheduled['data'] as List).cast<Map<String, dynamic>>()) {
    final klass = text(row['ktmc_name']);
    courses[klass] ??= CourseTask(
      classCode: klass,
      courseCode: text(row['kcbh']),
      courseName: text(row['kcmc_name']),
      className: klass,
      teachers: text(row['skls_name']),
      department: '',
      campus: '',
      mode: '',
      placement: '',
      firstDay: null,
      remark: '',
    );
  }

  meetings.sort((a, b) => a.weekday != b.weekday
      ? a.weekday.compareTo(b.weekday)
      : a.fromPeriod.compareTo(b.fromPeriod));
  return Timetable(
    term: term,
    courses: courses.values.toList(),
    meetings: meetings,
    periodPlans: {jwPlan: periods},
    firstMonday: firstMonday,
  );
}
