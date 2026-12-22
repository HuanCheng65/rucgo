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
  List<String> match(String name, {String outline = '', DateTime? due}) => [
        for (final m in matchObe([
          ObeCourseContent(
            course: ObeCourse(id: 'x', name: name),
            outline: outline,
            homeworks: [if (due != null) ObeHomework(id: '1', title: '', text: '', due: due)],
          ),
        ], courses, since: since))
          m.course.name,
      ];

  test('按名字：不计年份、班号与空白，课程名、班级名都算', () {
    expect(match('数据库系统-2026'), ['数据库系统']);
    expect(match('网络与通信'), ['计算机网络']);
  });

  test('按大纲：课程名与教师都写着才算，对上两门的不硬配', () {
    expect(match('DBMS 2026', outline: '课程名称 数据库系统 教师 张孝'), ['数据库系统']);
    expect(match('DBMS 2026', outline: '课程名称 数据库系统 教师 王一'), isEmpty);
    expect(match('DBMS 2026', outline: '数据库系统 先修 操作系统 张孝'), isEmpty);
  });

  test('对不上的：这学期有动静的单列，往期的不列', () {
    expect(match('DBMS 2026', due: DateTime(2026, 10)), ['DBMS 2026']);
    expect(match('DBMS 2026', due: DateTime(2026, 4)), isEmpty);
  });
}
