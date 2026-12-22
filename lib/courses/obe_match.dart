/// 把课程平台（OBE）上的课对到课表上。
///
/// 平台上的名字是老师起的（「DBMS 2026」），与课表常常不同。先比名字，再看课程大纲里写的
/// 课程名与教师；对不上的不硬配，单独算一门。
library;

import '../agenda/agenda.dart';
import '../systems/obe/obe.dart';
import 'my_course.dart';

/// 平台上的一门课和它的内容。
class ObeCourseContent {
  const ObeCourseContent({
    required this.course,
    this.outline = '',
    this.homeworks = const [],
    this.documents = const [],
  });

  final ObeCourse course;

  /// 大纲页上的文字，只用来对课表。
  final String outline;
  final List<ObeHomework> homeworks;
  final List<ObeFile> documents;

  /// [since] 以来有没有作业或课件。
  bool activeSince(DateTime since) =>
      homeworks.any((h) => [h.at, h.due].any((t) => t != null && !t.isBefore(since))) ||
      documents.any((d) => d.at != null && !d.at!.isBefore(since));
}

/// 平台的一门课归到了哪门课。
typedef ObeMatched = ({MyCourse course, ObeCourseContent content});

/// 各门平台课归到哪门课。课表里没有、[since] 以来也没有动静的是往期课程，不列。
List<ObeMatched> matchObe(List<ObeCourseContent> contents, List<MyCourse> courses, {required DateTime since}) => [
      for (final c in contents)
        if (_find(c, courses) case final course?)
          (course: course, content: c)
        else if (c.activeSince(since))
          (course: MyCourse(name: c.course.name, ids: [courseId('obe:${c.course.id}')]), content: c),
    ];

MyCourse? _find(ObeCourseContent content, List<MyCourse> courses) {
  final name = _bare(content.course.name);
  final named = [
    for (final c in courses)
      if (_bare(c.name) == name || c.ids.any((id) => _bare(id.substring(courseId('').length)) == name)) c,
  ];
  if (named.length == 1) return named.single;
  final outlined = [
    for (final c in courses)
      if (content.outline.contains(c.name) && c.teachers.any((t) => t.length > 1 && content.outline.contains(t))) c,
  ];
  return outlined.length == 1 ? outlined.single : null;
}

/// 去掉名字末尾的年份、班号与中间的空白：「微服务与区块链-2026」「网络与通信01班」。
String _bare(String name) =>
    name.replaceAll(RegExp(r'\s'), '').replaceFirst(RegExp(r'[-_（(]?\d+[)）]?班?$'), '').toLowerCase();
