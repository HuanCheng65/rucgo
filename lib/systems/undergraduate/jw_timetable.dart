import 'dart:developer' show log;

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
/// 有的本科生这两项是空的（2026-12-23 同学反馈，原因不明）。没有入学年份就用
/// [enrolledFallback]（学号开头的年份），再没有就从当前学年往前数 [_recentYears] 年；
/// 没有学制就一直列到当前学期。
///
/// 返回学期，以及当前学期的代码（在读期间才有，毕业了就是 null）。
(List<Term>, String?) parseJwTerms(
    Map<String, dynamic> dictionary, Map<String, dynamic> user,
    {int? enrolledFallback}) {
  if (dictionary['errorCode'] != 'success' || user['errorCode'] != 'success') {
    throw FormatException('学期清单返回 ${dictionary['errorCode']}，'
        '学生信息返回 ${user['errorCode']}');
  }
  final rows = ((dictionary['data'] as Map?)?['JwPublicXnxq'] as List?)
      ?.cast<Map<String, dynamic>>();
  if (rows == null) throw const FormatException('学期清单里没有 JwPublicXnxq');
  final info = (user['data'] as Map?)?['xsInfo'] as Map?;

  // 学期代码形如 2025-2026-1：学年开始的那一年，再一个序号。
  int startYear(String code) => int.parse(code.substring(0, 4));
  final current = rows.where((r) => r['sfdqxqcode'] == '1').firstOrNull;
  final currentCode = current?['id'] as String?;

  final years = int.tryParse('${info?['xz_name']}');
  final enrolled = int.tryParse('${info?['rxnf']}') ??
      enrolledFallback ??
      (currentCode == null ? null : startYear(currentCode) - _recentYears + 1);
  if (enrolled == null || (years == null && currentCode == null)) {
    throw FormatException('学生信息里没有入学年份或学制，学期清单里也没有当前学期：'
        '${info?['rxnf']}、${info?['xz_name']}');
  }

  bool notAfterCurrent(String code) =>
      current == null || code.compareTo(currentCode!) <= 0;

  final terms = [
    for (final row in rows)
      if ('${row['name']}' case final name
          when !name.contains('寒假') && !name.contains('暑假'))
        if ('${row['id']}' case final code
            when startYear(code) >= enrolled &&
                (years == null || startYear(code) < enrolled + years) &&
                notAfterCurrent(code))
          Term(code: code, name: name),
  ];
  final inRange = terms.any((t) => t.code == currentCode);
  return (terms, inRange ? currentCode : null);
}

/// 不知道哪年入学时往前列几个学年：本科学制最长五年，留一年余地。
const _recentYears = 6;

/// 学号开头四位是入学年份（如 `2022…`）。不像年份的给 null。
int? enrolledYearOf(String studentCode) {
  final match = RegExp(r'^(20\d\d)\d{4,}$').firstMatch(studentCode.trim());
  return match == null ? null : int.parse(match[1]!);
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
/// 一行排课是一个时段，节次见 [parseJwSlot]。`pkzcmx` 是全部上课周次
/// （`1,2,3,4,6,…`），`pkzc` 是给人看的写法（`1-4,6-16`）。课程以教学班
/// （`ktmc_name`，如「并行计算01班」）为单位。
///
/// `pkztcode` 只见过 `1`（上课）；网页把 `8` 画成一个「M」标记而不是课，这里也不
/// 当课。
///
/// **一行读不懂不能拖垮整张课表。**状态没见过、节次或周次解析不了、节次不在作息
/// 表里的那一行不上表，课仍列进本学期课程清单（和没排课的课一样），人至少知道有
/// 这门课。2026-12-01 内测同学的课表因为一个三节连上的时段整页加载失败。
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

  final known = {for (final p in periods) p.index};
  final courses = <String, CourseTask>{};
  final meetings = <Meeting>[];
  for (final row in (arrangements['data'] as List).cast<Map<String, dynamic>>()) {
    final state = '${row['pkztcode']}';
    if (state == '8') continue;
    final klass = text(row['ktmc_name']);
    final slots = state == '1' ? parseJwSlot(row['pksj'], row['pksjmx']) : null;
    final weeks = {
      for (final w in '${row['pkzcmx']}'.split(','))
        if (int.tryParse(w.trim()) case final int n) n,
    };
    if (slots != null &&
        weeks.isNotEmpty &&
        slots.every((s) => known.contains(s.from) && known.contains(s.to))) {
      for (final slot in slots) {
        meetings.add(Meeting(
          classCode: klass,
          weekday: slot.weekday,
          fromPeriod: slot.from,
          toPeriod: slot.to,
          room: text(row['js_name']),
          roomCode: '',
          weeksLabel: text(row['pkzc']),
          weeks: [for (var w = 1; w <= weekCount; w++) weeks.contains(w) ? '1' : '0']
              .join(),
          planCode: jwPlan,
        ));
      }
    } else {
      log('跳过读不懂的一行排课（$klass）：pkztcode=$state，'
          'pksj=${row['pksj']}，pksjmx=${row['pksjmx']}，pkzcmx=${row['pkzcmx']}', name: 'timetable');
    }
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

/// 一行排课占的时段：星期几，第几节到第几节。
typedef JwSlot = ({int weekday, int from, int to});

/// 读一行排课的节次。读不懂返回 null，由调用方决定怎么办。
///
/// `pksj` 是星期一位，后面每节两位：`20910` 是星期二第 9、10 节，`5111213` 是星期
/// 五第 11、12、13 节（2026-12-01 内测同学的真回包；先前只认五位，三节连上的课让
/// 整张课表报错）。`pksjmx` 是同一件事的逐节写法（`209,210`），`pksj` 读不懂时拿
/// 它兜底。
///
/// 节次不连续时拆成几段，各画各的，不把中间空着的节也涂上。
List<JwSlot>? parseJwSlot(Object? pksj, Object? pksjmx) {
  final compact = '${pksj ?? ''}'.trim();
  final cells = <(int, int)>[];
  if (RegExp(r'^[1-7](\d\d)+$').hasMatch(compact)) {
    final weekday = int.parse(compact[0]);
    for (var i = 1; i < compact.length; i += 2) {
      cells.add((weekday, int.parse(compact.substring(i, i + 2))));
    }
  } else {
    for (final part in '${pksjmx ?? ''}'.split(',')) {
      final cell = part.trim();
      if (!RegExp(r'^[1-7]\d\d$').hasMatch(cell)) return null;
      cells.add((int.parse(cell[0]), int.parse(cell.substring(1))));
    }
  }
  if (cells.any((c) => c.$2 == 0)) return null;
  cells.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  final slots = <JwSlot>[];
  for (final (weekday, period) in cells) {
    final last = slots.lastOrNull;
    if (last != null && last.weekday == weekday && period <= last.to + 1) {
      slots[slots.length - 1] = (weekday: weekday, from: last.from, to: period > last.to ? period : last.to);
    } else {
      slots.add((weekday: weekday, from: period, to: period));
    }
  }
  return slots.isEmpty ? null : slots;
}
