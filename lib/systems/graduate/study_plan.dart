/// 研究生系统「我的培养方案」（`wdpyfaapp`）：各课程类别的最低学分与方案里的课，
/// 以及按成绩与本学期课表算出的学分进度。
library;

import 'grades.dart';
import 'timetable.dart';

/// 培养方案里的一个课程类别与它的最低学分。
class PlanCategory {
  const PlanCategory({required this.code, required this.name, required this.minimum});

  /// `KCLBDM`。
  final String code;
  final String name;
  final double minimum;
}

/// 方案里的一门课。
class PlanCourse {
  const PlanCourse({
    required this.code,
    required this.name,
    required this.categoryCode,
    required this.credits,
    required this.requirement,
  });

  /// 课程代码 `KCDM`。成绩、课表里同一门课是同一个代码，靠它对上。
  final String code;
  final String name;
  final String categoryCode;
  final double credits;

  /// 「硕士必选」「否」这类，原样显示（`SFBX_DISPLAY`）。
  final String requirement;
}

/// 一份培养方案。
class StudyPlan {
  const StudyPlan({
    required this.name,
    required this.total,
    required this.categories,
    required this.pooled,
    required this.courses,
  });

  /// 「2026级学术硕士研究生081201 计算机系统结构」。
  final String name;

  /// 最低总学分。
  final double total;
  final List<PlanCategory> categories;

  /// 几个类别合起来的最低学分（「公共课不少于 6 学分」）；方案里没有合并要求时为
  /// null。成员是单列要求为 0 的那几类，见 [parseStudyPlan]。
  final ({double minimum, List<String> codes})? pooled;
  final List<PlanCourse> courses;
}

double _number(Object? value, String field) => switch (value) {
      final num n => n.toDouble(),
      final String s when double.tryParse(s) != null => double.parse(s),
      _ => throw FormatException('培养方案的 $field 是 ${value.runtimeType}「$value」，不是数'),
    };

String _text(Object? value) => value == null ? '' : '$value'.trim();

/// 方案代码：`gjxhcxdyfadm.do` 的第一行 `FADM`。
String parsePlanCode(Map<String, dynamic> body) {
  final rows = ((body['datas'] as Map?)?['gjxhcxdyfadm'] as Map?)?['rows'];
  final code = rows is List && rows.isNotEmpty ? (rows.first as Map)['FADM'] : null;
  if (code is! String || code.isEmpty) throw const FormatException('没有找到本人的培养方案代码（FADM）');
  return code;
}

/// 学分要求（`wdFacxPyfakclbxfyqcx.do`）与方案课程（`pyfakcxxcx.do`）拼成一份方案。
///
/// **合并组的成员是推断的。**合并组只给了学分（`falxdykclbxfyqhbzResults[].ZDXF`），
/// 网页上列成员的 `hbList` 在实测方案里是空的，正文写「公共课不少于 6 学分」。数下来
/// 是单列要求为 0 的几类（政治理论课、第一外语课、先修课）合起来算：各类单列要求加上
/// 合并组正好等于总学分（17 + 6 = 23）。这笔账对不上就是推断不成立，直接报错，不显示
/// 一个可能算错的进度。
StudyPlan parseStudyPlan(Object? requirements, Map<String, dynamic> courses) {
  if (requirements is! List || requirements.isEmpty) {
    throw FormatException('培养方案的学分要求是 ${requirements.runtimeType}，不是非空数组');
  }
  final head = requirements.first as Map<String, dynamic>;
  final summary = (head['falxzxfyqResults'] as List).cast<Map<String, dynamic>>().single;
  final total = _number(summary['ZDXF'], '最低总学分 ZDXF');
  final categories = [
    for (final row in (head['falxdykclbxfyqResults'] as List).cast<Map<String, dynamic>>())
      PlanCategory(
        code: _text(row['KCLBDM']),
        name: _text(row['KCLBDM_DISPLAY']),
        minimum: _number(row['ZDXF'], '类别「${row['KCLBDM_DISPLAY']}」的 ZDXF'),
      ),
  ];
  final groups = (head['falxdykclbxfyqhbzResults'] as List? ?? const []).cast<Map<String, dynamic>>();
  if (groups.length > 1) throw FormatException('培养方案有 ${groups.length} 个合并组，只认得一个');
  final individual = categories.fold<double>(0, (sum, c) => sum + c.minimum);
  ({double minimum, List<String> codes})? pooled;
  if (groups.isNotEmpty) {
    final minimum = _number(groups.single['ZDXF'], '合并组的 ZDXF');
    pooled = (minimum: minimum, codes: [for (final c in categories) if (c.minimum == 0) c.code]);
    if (individual + minimum != total) {
      throw FormatException('培养方案各类要求 $individual 加合并组 $minimum 不等于总学分 $total，合并组的成员推断不成立');
    }
  }

  final rows = ((courses['datas'] as Map?)?['pyfakcxxcx'] as Map?)?['rows'];
  if (rows is! List) throw FormatException('方案课程不是数组：${rows.runtimeType}');
  return StudyPlan(
    name: _text(summary['MC']),
    total: total,
    categories: categories,
    pooled: pooled,
    courses: [
      for (final row in rows.cast<Map<String, dynamic>>())
        PlanCourse(
          code: _text(row['KCDM']),
          name: _text(row['KCMC']),
          categoryCode: _text(row['KCLBDM']),
          credits: _number(row['XF'], '课程「${row['KCMC']}」的学分 XF'),
          requirement: _text(row['SFBX_DISPLAY']),
        ),
    ],
  );
}

/// 一门课在进度里的状态。
enum CourseState { earned, studying, open }

/// 一门课在某一行里怎么显示。
class ProgressCourse {
  const ProgressCourse({required this.code, required this.name, required this.credits, required this.state});

  final String code;
  final String name;
  final double credits;
  final CourseState state;
}

/// 进度的一行：一个类别，或合并组。
class ProgressRow {
  const ProgressRow({
    required this.names,
    required this.minimum,
    required this.earned,
    required this.studying,
    required this.courses,
  });

  /// 这一行包含的类别名。合并组有几个。
  final List<String> names;
  final double minimum;
  final double earned;

  /// 本学期在修、修完才算的学分。
  final double studying;
  final List<ProgressCourse> courses;
}

class CreditProgress {
  const CreditProgress({required this.total, required this.earned, required this.studying, required this.rows});

  final double total;
  final double earned;
  final double studying;
  final List<ProgressRow> rows;
}

/// 按成绩与本学期课表算学分进度。
///
/// - 已修：及格的成绩，按课程代码对到方案里的类别（不用成绩自带的类别代码：同一个
///   代码在成绩与方案里叫法不一致，2026-11-28 实见过）。同一门课重修过的只算一次。
/// - 在修：本学期课表里、还没有及格成绩的方案课程。课表不给学分，学分取方案里的。
/// - 方案外的课（方案正文说可选修全校研究生课）算进名为「选修课」的类别；方案里没有
///   这一类就单独成一行，不丢。方案外、正在修的课不知道学分，不计入在修。
CreditProgress creditProgress(StudyPlan plan, List<Grade> grades, List<CourseTask> current) {
  final byCode = {for (final c in plan.courses) c.code: c};
  final passed = <String, Grade>{};
  for (final g in grades) {
    if (g.passed) passed[g.code] ??= g;
  }
  final studyingCodes = {
    for (final t in current)
      if (!passed.containsKey(t.courseCode) && byCode.containsKey(t.courseCode)) t.courseCode,
  };

  final elective = plan.categories.where((c) => c.name == '选修课').firstOrNull;
  // 类别代码 → 这一类的课（方案内的全部，加上算进来的方案外已修课）。
  final coursesOf = <String, List<ProgressCourse>>{};
  for (final c in plan.courses) {
    (coursesOf[c.categoryCode] ??= []).add(ProgressCourse(
      code: c.code,
      name: c.name,
      credits: c.credits,
      state: passed.containsKey(c.code)
          ? CourseState.earned
          : studyingCodes.contains(c.code)
              ? CourseState.studying
              : CourseState.open,
    ));
  }
  const outside = '';
  for (final g in passed.values) {
    if (byCode.containsKey(g.code)) continue;
    (coursesOf[elective?.code ?? outside] ??= [])
        .add(ProgressCourse(code: g.code, name: g.course, credits: g.credits, state: CourseState.earned));
  }

  double sum(Iterable<ProgressCourse> cs, CourseState s) =>
      cs.where((c) => c.state == s).fold(0, (a, c) => a + c.credits);
  ProgressRow row(List<PlanCategory> cats, double minimum) {
    final cs = [for (final c in cats) ...?coursesOf[c.code]];
    return ProgressRow(
      names: [for (final c in cats) c.name],
      minimum: minimum,
      earned: sum(cs, CourseState.earned),
      studying: sum(cs, CourseState.studying),
      courses: cs,
    );
  }

  final pooled = plan.pooled;
  final rows = <ProgressRow>[
    for (final c in plan.categories)
      if (pooled == null || !pooled.codes.contains(c.code)) row([c], c.minimum),
    if (pooled != null)
      // 合并组里没有带学分课程的类别（先修课）不写进名字：它不贡献学分，写上只添乱。
      row([
        for (final c in plan.categories)
          if (pooled.codes.contains(c.code) && (coursesOf[c.code] ?? const []).any((x) => x.credits > 0)) c,
      ], pooled.minimum),
    if (coursesOf[outside] case final cs?)
      ProgressRow(names: const [], minimum: 0, earned: sum(cs, CourseState.earned), studying: 0, courses: cs),
  ]
    // 服务端给的类别顺序没有规律；要求多的排前面，看一眼就知道大头在哪。
    ..sort((a, b) => b.minimum.compareTo(a.minimum));
  final all = [for (final r in rows) ...r.courses];
  return CreditProgress(
    total: plan.total,
    earned: sum(all, CourseState.earned),
    studying: sum(all, CourseState.studying),
    rows: rows,
  );
}
