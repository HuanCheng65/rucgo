/// 研究生系统「课表查询」模块（`kbcxapp`）里的全校课程，解析成 [CourseOffering]。
library;

import '../course_catalog.dart';
import 'timetable.dart';

/// 整数字段：这个模块有时把整数写成 `34.0`（2026-11-29 真机踩到总学时），收；
/// 带小数部分的照样抛出。
int _whole(Object? value, String field) =>
    value is num && value == value.roundToDouble() ? value.toInt() : gsappInt(value, field);

/// 一行 `zkbxxck`，2026-11-29 实测。上课时间地点（`PKSJDD`）以分号分段。
CourseOffering parseGraduateCourse(Map<String, dynamic> json) {
  final name = gsappText(json['KCMC']);
  final credits = json['XF'];
  if (credits is! num) throw FormatException('课程「$name」的学分是 ${credits.runtimeType}「$credits」');
  return CourseOffering(
    code: gsappText(json['KCDM']),
    name: name,
    className: gsappText(json['BJMC']),
    department: gsappText(json['KKDW_DISPLAY']),
    category: gsappText(json['KCFLDM_DISPLAY']),
    credits: credits.toDouble(),
    hours: _whole(json['ZXS'], '课程「$name」的总学时'),
    teacher: gsappText(json['RKJS']),
    campus: gsappText(json['XQDM_DISPLAY']),
    sessions: [
      for (final part in gsappText(json['PKSJDD']).split(';'))
        if (part.trim().isNotEmpty) parseGraduateSession(part),
    ],
    enrolled: _whole(json['XKRS'], '课程「$name」的选课人数'),
    capacity: _whole(json['KRL'], '课程「$name」的课容量'),
  );
}

CoursePage parseCoursePage(Map<String, dynamic> body) {
  final rows = gsappRows(body, 'zkbxxck');
  final total = ((body['datas'] as Map)['zkbxxck'] as Map)['totalSize'];
  if (total is! int) throw FormatException('课程查询的 totalSize 是 ${total.runtimeType}');
  return (total: total, courses: [for (final row in rows) parseGraduateCourse(row)]);
}

/// 课表查询模块自己的学期清单（`loadXnxqList.do`）：`[{DM, MC}]`，新的在前，第一条
/// 就是当前学期。与课表模块的学期清单字段名不同。
List<Term> parseCourseTerms(Object? body) {
  if (body is! List) throw FormatException('学期清单是 ${body.runtimeType}，不是数组');
  return [
    for (final row in body.cast<Map<String, dynamic>>())
      Term(code: gsappText(row['DM']), name: gsappText(row['MC'])),
  ];
}
