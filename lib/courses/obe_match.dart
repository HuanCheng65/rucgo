/// 把课程平台（OBE）上的课对到课表上。
///
/// 平台上的名字是老师起的（「DBMS 2026」），与课表常常不同。先比名字与大纲里的课程名；大纲
/// 常常只有教师姓名，那位老师这学期只教一门时就是它。对不上的不硬配，单独算一门。
library;

import '../agenda/agenda.dart';
import '../systems/obe/obe.dart';
import 'my_course.dart';

/// 平台上的一门课和它的内容。
class ObeCourseContent {
  const ObeCourseContent({
    required this.course,
    this.outline = (course: '', teacher: ''),
    this.homeworks = const [],
    this.documents = const [],
  });

  final ObeCourse course;

  /// 只用来对课表。
  final ObeOutline outline;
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
List<ObeMatched> matchObe(List<ObeCourseContent> contents, List<MyCourse> courses, {required DateTime since}) {
  final named = [for (final c in contents) _named(c, courses)];
  // 名字对上了的课不再让给别的；往期的课教师相同，也不算。
  final rest = [for (final c in courses) if (!named.contains(c)) c];
  final taught = [
    for (final (i, c) in contents.indexed) named[i] == null && c.activeSince(since) ? _taught(c, rest) : null,
  ];
  return [
    for (final (i, c) in contents.indexed)
      if (named[i] case final course?)
        (course: course, content: c)
      // 两门平台课都指向同一门时，说不准是哪一门。
      else if (taught[i] case final course? when taught.where((t) => t == course).length == 1)
        (course: course, content: c)
      else if (c.activeSince(since))
        (course: MyCourse(name: c.course.name, ids: [courseId('obe:${c.course.id}')]), content: c),
  ];
}

MyCourse? _named(ObeCourseContent content, List<MyCourse> courses) {
  final names = {_bare(content.course.name), _bare(content.outline.course)}..remove('');
  return _only([
    for (final c in courses)
      if (names.contains(_bare(c.name)) || c.ids.any((id) => names.contains(_bare(id.substring(courseId('').length))))) c,
  ]);
}

/// 大纲里的教师这学期教的那一门，教几门时是 null。
MyCourse? _taught(ObeCourseContent content, List<MyCourse> courses) {
  final teachers = teacherNames(content.outline.teacher).toSet();
  return _only([for (final c in courses) if (c.teachers.any(teachers.contains)) c]);
}

MyCourse? _only(List<MyCourse> found) => found.length == 1 ? found.single : null;

/// 去掉名字末尾的年份、班号与中间的空白：「微服务与区块链-2026」「网络与通信01班」。
String _bare(String name) =>
    name.replaceAll(RegExp(r'\s'), '').replaceFirst(RegExp(r'[-_（(]?\d+[)）]?班?$'), '').toLowerCase();
