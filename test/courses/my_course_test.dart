import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/courses/my_course.dart';
import 'package:rucgo/l10n/l10n_zh.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/ui/courses/course_rows.dart';

import '../mail/fake_mail.dart';
import 'samples.dart';

void main() {
  setUpAll(initializeDateFormatting);

  test('教师姓名去掉标注', () {
    expect(teacherNames('张当,路克利,庄佳萍[辅讲]'), ['张当', '路克利', '庄佳萍']);
    expect(teacherNames('刘敏（主讲）、王强'), ['刘敏', '王强']);
    expect(teacherNames(''), isEmpty);
  });

  test('讲授与上机两个班是同一门课，每周的课合在一起', () {
    final courses = coursesOf(sampleTimetable());
    expect([for (final c in courses) c.name], ['传播学概论', '社会调查方法', '数据库系统', '大学英语']);
    final db = courses[2];
    expect(db.ids, [courseId('数据库系统01班'), courseId('数据库系统上机01班')]);
    expect(slotsText(L10nZh(), db.slots), '周一 第 1–2 节、周三 第 9–10 节');
    expect(db.owns(AgendaLink(to: courseId('数据库系统上机01班'), title: '数据库系统')), isTrue);
    expect(db.owns(null), isFalse);
  });

  test('前后半学期换教室：概览写一次，课程页各写一行', () {
    const course = MyCourse(name: '甲', ids: ['course:甲01'], slots: [
      (weekday: 2, from: 7, to: 8, room: '明德 0302'),
      (weekday: 2, from: 7, to: 8, room: '立德 0506'),
    ]);
    expect(slotsText(L10nZh(), course.slots), '周二 第 7–8 节');
    expect(slotsWithRooms(L10nZh(), course.slots), '周二 第 7–8 节，明德 0302\n周二 第 7–8 节，立德 0506');
  });

  test('邮件归到哪门课：标题写了课程名的看标题，没写的看发件人', () {
    const liu = MailPerson('liu@example.edu.cn', '刘敏');
    const maths = MyCourse(name: '高等数学', ids: ['course:高等数学01'], teachers: ['刘敏']);
    const mathsA = MyCourse(name: '高等数学A', ids: ['course:高等数学A01'], teachers: ['刘敏']);
    const other = MyCourse(name: '大学英语', ids: ['course:大学英语01'], teachers: ['王强']);
    final all = [maths, mathsA, other];
    final mails = [
      mailOf(1, '高等数学A 期中安排', mailNow, [], from: liu).summary,
      mailOf(2, '答疑时间', mailNow, [], from: liu).summary,
      mailOf(3, '大学英语口语分组', mailNow, [], from: const MailPerson('a@example.com', '助教')).summary,
      mailOf(4, '无关', mailNow, [], from: const MailPerson('b@example.com', '某公司')).summary,
    ];
    List<int> of(MyCourse c) => [for (final m in mailsAbout(c, mails, all)) m.uid];
    expect(of(maths), [2]);
    expect(of(mathsA), [1, 2]);
    expect(of(other), [3]);
  });

  test('截止还有多久', () {
    final l10n = L10nZh();
    final now = DateTime(2026, 12, 22, 13, 42);
    (String, String, bool) left(TodoDue due) {
      final d = dueLeft(l10n, due, now);
      return (d.left, d.at, d.near);
    }

    expect(left(TodoDue.at(DateTime(2026, 12, 23, 22))), ('明天', '22:00', true));
    expect(left(TodoDue.day(DateTime(2026, 12, 24))), ('后天', '12月24日', false));
    expect(left(TodoDue.at(DateTime(2026, 12, 31, 22))), ('9 天', '12月31日 22:00', false));
    expect(left(TodoDue.day(DateTime(2026, 12, 22))), ('今天', '12月22日', true));
    // 今天的时刻已经过了。
    expect(left(TodoDue.at(DateTime(2026, 12, 22, 9))), ('已截止', '12月22日 09:00', true));
  });
}
