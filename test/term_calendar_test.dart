import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';

/// 2026-11-28 从门户取的 2026 秋季学期校历（9/7 到次年 4/4），只留了校历这一类；
/// 课、个人日程全部去掉。
List<ScheduleDay> _days() =>
    parseSchedule(asJsonList(File('test/fixtures/term_calendar.json').readAsStringSync()));

void main() {
  final term = TermCalendar.from(_days(), today: DateTime(2026, 11, 28));

  test('开学到放寒假：共 18 周，11 月 28 日是第 12 周', () {
    expect(term.termStart, DateTime(2026, 9, 7));
    expect(term.breakStart, DateTime(2027, 1, 11));
    expect(term.weekCount, 18);
    expect(term.weekOf(DateTime(2026, 11, 28)), 12);
    expect(term.weekOf(DateTime(2027, 1, 11)), isNull);
  });

  test('考试周每天一条，并成一个节点；节日放假去掉「放假」两个字', () {
    final upcoming = term.after(DateTime(2026, 11, 28));
    expect(upcoming.map((m) => (m.kind, m.name, m.start, m.end)), [
      (MilestoneKind.exams, '考试周', DateTime(2026, 12, 28), DateTime(2027, 1, 8)),
      (MilestoneKind.vacation, '寒假', DateTime(2027, 1, 11), DateTime(2027, 1, 11)),
      (MilestoneKind.termStart, '学期开始', DateTime(2027, 2, 22), DateTime(2027, 2, 22)),
    ]);
    final national = term.milestones.firstWhere((m) => m.name == '国庆节');
    expect((national.start, national.end), (DateTime(2026, 10, 1), DateTime(2026, 10, 7)));
  });

  test('调课、会议、运动会不是节点', () {
    expect(term.milestones.map((m) => m.name),
        isNot(anyOf(contains('上星期二的课'), contains('新生运动会'), contains('学位评定委员会会议'))));
  });

  test('考试周里、放假时知道自己在哪个节点', () {
    expect(term.during(DateTime(2026, 12, 30))?.name, '考试周');
    expect(term.during(DateTime(2026, 10, 3))?.name, '国庆节');
    expect(term.during(DateTime(2026, 11, 28)), isNull);
  });

  test('找不到开学就直说，不猜', () {
    expect(() => TermCalendar.from(_days(), today: DateTime(2026, 9, 1)), throwsStateError);
  });
}
