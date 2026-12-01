import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/ui/assistant/intro_examples.dart';


typedef X = IntroExample;

// 2026 秋季学期：9 月 7 日开学，国庆放假七天，1 月 4 日起考试周两周，1 月 18 日放寒假。
final _fall = TermCalendar(
  termStart: DateTime(2026, 9, 7),
  breakStart: DateTime(2027, 1, 18),
  milestones: [
    Milestone(kind: MilestoneKind.termStart, name: '学期开始', start: DateTime(2026, 9, 7), end: DateTime(2026, 9, 7)),
    Milestone(kind: MilestoneKind.holiday, name: '国庆节', start: DateTime(2026, 10, 1), end: DateTime(2026, 10, 7)),
    Milestone(kind: MilestoneKind.holiday, name: '元旦', start: DateTime(2027, 1, 1), end: DateTime(2027, 1, 1)),
    Milestone(kind: MilestoneKind.exams, name: '考试周', start: DateTime(2027, 1, 4), end: DateTime(2027, 1, 15)),
    Milestone(kind: MilestoneKind.vacation, name: '寒假', start: DateTime(2027, 1, 18), end: DateTime(2027, 1, 18)),
  ],
);

void main() {
  test('学期中的工作日上午：今天的课、下午的研讨间、校园卡、要截止的通知', () {
    expect(introExamples(DateTime(2026, 12, 1, 11, 30), _fall),
        [X.todayClasses, X.roomAfternoon, X.card, X.deadlines]);
  });

  test('课问哪一天：五点以后问明天，周五晚上与周六问下周一，周日问明天', () {
    expect(introExamples(DateTime(2026, 12, 1, 19), _fall).take(2), [X.tomorrowClasses, X.roomTomorrow]);
    expect(introExamples(DateTime(2026, 12, 4, 19), _fall).first, X.mondayClasses);
    expect(introExamples(DateTime(2026, 12, 5, 10), _fall).first, X.mondayClasses);
    expect(introExamples(DateTime(2026, 12, 6, 15), _fall).take(2), [X.tomorrowClasses, X.roomTonight]);
  });

  test('晚上九点以后校园卡换成宿舍电量', () {
    expect(introExamples(DateTime(2026, 12, 1, 22), _fall), contains(X.power));
    expect(introExamples(DateTime(2026, 12, 1, 22), _fall), isNot(contains(X.card)));
  });

  test('考试周前一周起：考试与成绩排到最前', () {
    expect(introExamples(DateTime(2026, 12, 27, 10), _fall).take(2), isNot(contains(X.exams)));
    expect(introExamples(DateTime(2026, 12, 28, 10), _fall).take(2), [X.exams, X.grades]);
    expect(introExamples(DateTime(2027, 1, 6, 10), _fall).take(2), [X.exams, X.grades]);
  });

  test('节日放假：没有课和研讨间', () {
    expect(introExamples(DateTime(2026, 10, 2, 10), _fall), [X.card, X.deadlines, X.certificate, X.grades]);
  });

  test('考完、寒假：没有课和研讨间，成绩在前', () {
    for (final day in [DateTime(2027, 1, 16, 10), DateTime(2027, 2, 1, 10)]) {
      final picked = introExamples(day, _fall);
      expect(picked, isNot(contains(X.todayClasses)), reason: '$day');
      expect(picked, isNot(contains(X.roomAfternoon)), reason: '$day');
      expect(picked.first, X.grades, reason: '$day');
      expect(picked, hasLength(introExampleCount));
    }
  });

  test('还没取到校历：照学期中排，不提考试与成绩', () {
    expect(introExamples(DateTime(2027, 1, 6, 10), null), [X.todayClasses, X.roomAfternoon, X.card, X.deadlines]);
  });

  test('不是学生：不提课、考试与成绩', () {
    final picked = introExamples(DateTime(2027, 1, 6, 10), _fall, student: false);
    expect(picked, [X.card, X.deadlines, X.certificate]);
  });
}
