/// 研究生系统「课表查询」模块（`kbcxapp`）里的全校课程。
library;

import 'timetable.dart';

/// 一门开课（一个教学班）。字段照 `zkbxxck` 的行，2026-11-29 实测。
class CourseOffering {
  const CourseOffering({
    required this.code,
    required this.name,
    required this.className,
    required this.department,
    required this.category,
    required this.credits,
    required this.hours,
    required this.language,
    required this.teacher,
    required this.campus,
    required this.sessions,
    required this.capacity,
    required this.enrolled,
  });

  /// 课程代码（`KCDM`）。
  final String code;
  final String name;

  /// 教学班名（`BJMC`）。多数与课程名相同，不同时（如「专硕」「金融EMBA2025级」）
  /// 才值得显示。
  final String className;

  /// 开课单位，如「经济学院」。
  final String department;

  /// 课程分类，如「学术学位课程」「专业学位课程」。
  final String category;
  final double credits;
  final int hours;

  /// 授课语言，如「中文」。
  final String language;
  final String teacher;
  final String campus;

  /// 上课时间地点，服务端写成一串、以分号分段（`PKSJDD`），一段一条，原样保留：
  /// 「1-3,5-8周 星期四[1-4节]经济学部楼G023」。未排课的为空。
  final List<String> sessions;

  /// 课容量（`KRL`）与选课人数（`XKRS`）。
  final int capacity;
  final int enrolled;

  factory CourseOffering.fromJson(Map<String, dynamic> json) {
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
      language: gsappText(json['SKYYDM_DISPLAY']),
      teacher: gsappText(json['RKJS']),
      campus: gsappText(json['XQDM_DISPLAY']),
      sessions: [
        for (final part in gsappText(json['PKSJDD']).split(';'))
          if (part.trim().isNotEmpty) part.trim(),
      ],
      capacity: _whole(json['KRL'], '课程「$name」的课容量'),
      enrolled: _whole(json['XKRS'], '课程「$name」的选课人数'),
    );
  }
}

/// 整数字段：这个模块有时把整数写成 `34.0`（2026-11-29 真机踩到总学时），收；
/// 带小数部分的照样抛出。
int _whole(Object? value, String field) =>
    value is num && value == value.roundToDouble() ? value.toInt() : gsappInt(value, field);

/// 一页搜索结果。
typedef CoursePage = ({int total, List<CourseOffering> courses});

CoursePage parseCoursePage(Map<String, dynamic> body) {
  final rows = gsappRows(body, 'zkbxxck');
  final total = ((body['datas'] as Map)['zkbxxck'] as Map)['totalSize'];
  if (total is! int) throw FormatException('课程查询的 totalSize 是 ${total.runtimeType}');
  return (total: total, courses: [for (final row in rows) CourseOffering.fromJson(row)]);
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
