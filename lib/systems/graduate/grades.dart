import 'timetable.dart';

/// 一门课的成绩，来自研究生系统「我的成绩」（`wdcjapp`）。
///
/// 字段含义是系统自己的元数据给的（`wdcj.do?*json=1` 的 `xscjcx` 模型），不是猜的。
class Grade {
  const Grade({
    required this.term,
    required this.code,
    required this.course,
    required this.category,
    required this.credits,
    required this.score,
    required this.scale,
    required this.passed,
    required this.attempt,
    this.teacher = '',
    this.percent,
    this.gradePoint,
  });

  factory Grade.fromJson(Map<String, dynamic> json) {
    final credits = json['XF'];
    if (credits is! num) {
      throw FormatException('学分 XF 是 ${credits.runtimeType}，不是数字');
    }
    final passed = json['SFJG'];
    if (passed != 0 && passed != 1) {
      throw FormatException('是否及格 SFJG 是「$passed」，预期 0 或 1');
    }
    return Grade(
      term: Term.fromJson(json),
      code: gsappText(json['KCDM']),
      course: gsappText(json['KCMC']),
      category: gsappText(json['KCLBMC']),
      credits: credits.toDouble(),
      score: gsappText(json['CJXSZ']),
      scale: gsappText(json['CJFZDM_DISPLAY']),
      passed: passed == 1,
      attempt: gsappText(json['KSXZDM_DISPLAY']),
      teacher: gsappText(json['FZJSXM']),
      percent: json['DYBFZCJ'] is num ? json['DYBFZCJ'] as num : null,
      gradePoint: json['JDZ'] is num ? json['JDZ'] as num : null,
    );
  }

  final Term term;

  /// 课程代码 `KCDM`。培养方案、课表里同一门课是同一个代码。
  final String code;
  final String course;

  /// 「第一外语课」「专业必修课」这类。
  final String category;

  final double credits;

  /// 网页「成绩」一列显示的那个值（`CJXSZ`）：百分制是分数，通过制是「P」。
  ///
  /// 不用 `CJ`：通过制的课那里是一个内部码（实测「201」），不是给人看的。
  final String score;

  /// 「百分制」「通过制」。
  final String scale;

  final bool passed;

  /// 「首修」「重修」。
  final String attempt;

  /// 负责教师（`FZJSXM`），常是空的。
  final String teacher;

  /// 对应百分制成绩（`DYBFZCJ`）：通过制的课也折成一个百分制分数。
  final num? percent;

  /// 绩点值（`JDZ`）。
  final num? gradePoint;
}

/// 全部成绩，按学期分组，新学期在前；学期内保持接口给的次序。
///
/// 分页接口一次要全部（999 条一页）。实际条数超过一页说明这个假设破了，直接抛，
/// 不悄悄只显示前 999 条。
List<(Term, List<Grade>)> parseGrades(Map<String, dynamic> body) {
  final rows = gsappRows(body, 'xscjcx');
  final total = (body['datas'] as Map)['xscjcx']['totalSize'];
  if (total is! int || total != rows.length) {
    throw FormatException('成绩共 $total 条，一页只拿到 ${rows.length} 条');
  }
  final byTerm = <String, (Term, List<Grade>)>{};
  for (final row in rows) {
    final grade = Grade.fromJson(row);
    (byTerm[grade.term.code] ??= (grade.term, <Grade>[])).$2.add(grade);
  }
  return byTerm.values.toList()..sort((a, b) => b.$1.code.compareTo(a.$1.code));
}
