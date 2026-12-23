/// 「我的课程」里的一门课，以及别处的东西（作业、待办、邮件）怎么算到它名下。
///
/// 这里不存数据：课来自课表，作业、待办、邮件各在各的地方，打开时按课程归拢。
library;

import '../agenda/agenda.dart';
import '../mail/mail_client.dart' show MailSummary;
import '../systems/graduate/timetable.dart';

/// 每周的一次课。
typedef CourseSlot = ({int weekday, int from, int to, String room});

/// 本学期的一门课。讲授与上机分两个班的，是同一门。
class MyCourse {
  const MyCourse({required this.name, required this.ids, this.teachers = const [], this.slots = const []});

  final String name;

  /// 各个班的编号，见 [courseId]。至少一个。
  final List<String> ids;

  /// 教师姓名，不带「[辅讲]」这类标注。
  final List<String> teachers;

  /// 每周什么时候上，早的在前。没有排课是空的。
  final List<CourseSlot> slots;

  /// 新加的东西关联到它。
  AgendaLink get link => AgendaLink(to: ids.first, title: name);

  bool owns(AgendaLink? link) => link != null && ids.contains(link.to);
}

/// 课表里的各门课，按课表的次序。
List<MyCourse> coursesOf(Timetable timetable) {
  final byName = <String, List<CourseTask>>{};
  for (final c in timetable.courses) {
    (byName[c.courseName] ??= []).add(c);
  }
  return [
    for (final MapEntry(key: name, value: tasks) in byName.entries)
      MyCourse(
        name: name,
        ids: {for (final t in tasks) courseId(t.className)}.toList(),
        teachers: {for (final t in tasks) ...teacherNames(t.teachers)}.toList(),
        // 前半学期与后半学期换教室的，周几第几节相同，教室各写一次。
        slots: {
          for (final m in timetable.meetings)
            if (tasks.any((t) => t.classCode == m.classCode))
              (weekday: m.weekday, from: m.fromPeriod, to: m.toPeriod, room: m.room),
        }.toList()
          ..sort((a, b) => a.weekday != b.weekday ? a.weekday - b.weekday : a.from - b.from),
      ),
  ];
}

/// 「张当,路克利,庄佳萍[辅讲]」里的姓名。
List<String> teacherNames(String teachers) => [
      for (final part in teachers.split(RegExp(r'[,，、;；]')))
        if (part.replaceAll(RegExp(r'[\[(（【].*'), '').trim() case final name when name.isNotEmpty) name,
    ];

/// [mails] 里与 [course] 有关的，次序不变。
///
/// 标题写了课程名的归那门课；没写的看发件人是不是任课教师。一位老师教两门、标题又没写
/// 是哪门的，两门里都有。
List<MailSummary> mailsAbout(MyCourse course, Iterable<MailSummary> mails, Iterable<MyCourse> courses) => [
      for (final mail in mails)
        if (_named(mail.subject, courses) case final named
            when named.isEmpty
                ? course.teachers.any((t) => t.length > 1 && mail.from.name.contains(t))
                : named.contains(course.name))
          mail,
    ];

/// 标题里写了哪几门课。写着「高等数学A」时不算「高等数学」。
Set<String> _named(String subject, Iterable<MyCourse> courses) {
  final hits = {for (final c in courses) if (subject.contains(c.name)) c.name};
  return {for (final h in hits) if (!hits.any((o) => o != h && o.contains(h))) h};
}
