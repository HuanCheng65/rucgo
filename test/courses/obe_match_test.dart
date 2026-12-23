import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/courses/my_course.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/systems/obe/obe.dart';

void main() {
  const courses = [
    MyCourse(name: '数据库系统', ids: ['course:数据库系统01班'], teachers: ['张孝']),
    MyCourse(name: '计算机网络', ids: ['course:网络与通信01'], teachers: ['李宁远']),
    MyCourse(name: '操作系统', ids: ['course:操作系统01班'], teachers: ['张孝']),
  ];
  final since = DateTime(2026, 9);
  final now = DateTime(2026, 10), before = DateTime(2026, 4);
  ObeCourseContent obe(String name, {String course = '', String teacher = '', DateTime? due}) => ObeCourseContent(
        course: ObeCourse(id: name, name: name),
        outline: (course: course, teacher: teacher),
        homeworks: [if (due != null) ObeHomework(id: '1', title: '', text: '', due: due)],
      );
  List<String> match(List<ObeCourseContent> contents, [List<MyCourse> within = courses]) =>
      [for (final m in matchObe(contents, within, since: since)) m.course.name];

  test('按名字：不计年份、班号与空白，课程名、班级名、大纲里的课程名都算', () {
    expect(match([obe('数据库系统-2026'), obe('网络与通信')]), ['数据库系统', '计算机网络']);
    expect(match([obe('DBMS 2026', course: '数据库系统')]), ['数据库系统']);
  });

  test('大纲只有教师：这学期只教一门才算，教两门的单列', () {
    expect(match([obe('网络 2026', teacher: '李宁远', due: now)]), ['计算机网络']);
    expect(match([obe('DBMS 2026', teacher: '张孝', due: now)]), ['DBMS 2026']);
    // 另一门已经按名字对上了，剩下的就是这一门。
    expect(match([obe('DBMS 2026', teacher: '张孝', due: now), obe('操作系统')]), ['数据库系统', '操作系统']);
  });

  test('同一位老师的两门平台课都对不上名字时，不硬配', () {
    expect(match([obe('甲', teacher: '李宁远', due: now), obe('乙', teacher: '李宁远', due: now)]), ['甲', '乙']);
    // 往期那门不来争。
    expect(match([obe('甲', teacher: '李宁远', due: before), obe('乙', teacher: '李宁远', due: now)]), ['计算机网络']);
  });

  test('对不上的：这学期有动静的单列，往期的不列', () {
    expect(match([obe('DBMS 2026', due: now)]), ['DBMS 2026']);
    expect(match([obe('DBMS 2026', due: before)]), isEmpty);
  });
}
