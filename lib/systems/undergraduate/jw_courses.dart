/// 本科教务「全校课程表」（资源码 XSMH0703）的课程，解析成 [CourseOffering]。
library;

import '../course_catalog.dart';

String _text(Object? value) {
  final text = '${value ?? ''}'.trim();
  return text == 'null' ? '' : text;
}

int _int(Object? value, String field) => switch (value) {
      final int n => n,
      final num n when n == n.roundToDouble() => n.toInt(),
      final String s when int.tryParse(s) != null => int.parse(s),
      _ => throw FormatException('$field 是 ${value.runtimeType}「$value」，不是整数'),
    };

/// 一行 `findQxxKckbKcqdList`，2026-11-29 实测。上课信息（`kksjdd`）只有请求带上
/// 本学期的排课模式（`pkgl002id`）才回，否则是空串；以分号分段。
CourseOffering parseUndergraduateCourse(Map<String, dynamic> json) {
  final name = _text(json['kcmc_name']);
  final credits = json['zxf'];
  final parsedCredits = switch (credits) {
    final num n => n.toDouble(),
    final String s when double.tryParse(s) != null => double.parse(s),
    _ => throw FormatException('课程「$name」的学分是 ${credits.runtimeType}「$credits」'),
  };
  return CourseOffering(
    code: _text(json['kcbh']),
    name: name,
    className: _text(json['ktmc_name']),
    department: _text(json['kkdw_name']),
    category: _text(json['kclb_name']),
    credits: parsedCredits,
    hours: _int(json['zxs'], '课程「$name」的总学时'),
    teacher: _text(json['skls_name']),
    campus: '',
    sessions: [
      for (final part in _text(json['kksjdd']).split(';'))
        if (part.trim().isNotEmpty) parseUndergraduateSession(part),
    ],
    enrolled: _int(json['xxrs'], '课程「$name」的修读人数'),
    capacity: null,
  );
}

CoursePage parseUndergraduateCoursePage(Map<String, dynamic> body) {
  if (body['errorCode'] != 'success') {
    throw FormatException('全校课程表返回 errorCode=${body['errorCode']}：${body['errorMessage']}');
  }
  final data = body['data'] as Map;
  final items = (data['items'] as List).cast<Map<String, dynamic>>();
  return (total: _int(data['rowCount'], '全校课程表的 rowCount'), courses: [for (final i in items) parseUndergraduateCourse(i)]);
}
