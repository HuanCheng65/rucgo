import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';

/// 2026-09-05 从门户日程中心取下的真实返回，只把课程名与教师姓名换成了占位符。
///
/// 三天：一天有整天的校历加两节课，一天只有课，一天什么都没有——**最后那天连
/// `events` 这个键都没有**，那是这份样本要守住的东西。
List<ScheduleDay> _days() => parseSchedule(
    asJsonList(File('test/fixtures/schedule.json').readAsStringSync()));

void main() {
  test('按天分组，没有事的那天也在', () {
    final days = _days();

    expect(days.map((d) => d.day), [
      DateTime(2026, 9, 7),
      DateTime(2026, 9, 8),
      DateTime(2026, 9, 9),
    ]);
    expect(days.last.events, isEmpty);
  });

  test('课带着教室与起止时刻', () {
    final course = _days().first.events.firstWhere((e) => e.category == '课表');

    expect(course.title, '计算机网络01');
    expect(course.location, '立德807');
    expect(course.from, DateTime(2026, 9, 7, 14));
    expect(course.to, DateTime(2026, 9, 7, 16, 45));
    expect(course.categoryId, -2);
    expect(course.allDay, isFalse);
  });

  test('整天的事认得出来', () {
    // 接口没有这个标记，靠 00:00–23:59 认。校历那些整天的事都是这个区间。
    final term = _days().first.events.first;

    expect(term.title, '学期开始');
    expect(term.category, '校历');
    expect(term.allDay, isTrue);
  });

  test('整天的事排在前面，其余按时刻', () {
    final events = _days().first.events;

    expect(events.map((e) => e.title), ['学期开始', '计算机网络01', '学术写作01']);
  });

  test('形状不符时抛出，不当成空', () {
    // 一天没有事与「这个接口的返回变了」是两回事。后者要响亮地失败，否则界面
    // 显示的是「今天没有安排」，而真相是数据没解析出来。
    expect(() => parseSchedule([
          {'day': '2026-09-07 00:00:00', 'events': '不是数组'}
        ]), throwsA(isA<FormatException>()));
    expect(() => parseSchedule([
          {'day': '不是时刻'}
        ]), throwsA(isA<FormatException>()));
    expect(() => asJsonList('{"result": null}'), throwsA(isA<FormatException>()));
  });
}
