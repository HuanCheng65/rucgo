import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';

/// 2026-09-05 从门户日程中心取下的真实返回，区间是 9 月 14 日到 10 月 11 日，
/// 只把课程名与教师姓名换成了占位符。
///
/// 这四周正好把要标的几类都碰上了：调课（9/20 上星期二的课、10/10 上星期三的
/// 课）、连着好几天的假期（中秋、国庆）、一天两条（10/3 国庆节放假与校庆）。
CalendarNotes _notes() => CalendarNotes.from(parseSchedule(
    asJsonList(File('test/fixtures/calendar.json').readAsStringSync())));

void main() {
  test('只留校历，课表那一类不算备注', () {
    // 同一份返回里课与校历混在一起。把课也当成备注，每一天都会顶着一行自己的
    // 课名，而那些课格子里已经画着了。
    final notes = _notes();

    expect(notes.on(DateTime(2026, 9, 20)), ['上星期二的课']);
    // 9 月 14 日是星期一，有课，没有校历。
    expect(notes.on(DateTime(2026, 9, 14)), isEmpty);
  });

  test('调课标得出来', () {
    // 这是校历唯一能说、而课表说不了的事：周次位图里 9 月 20 日那个星期日是空的。
    final notes = _notes();

    expect(notes.on(DateTime(2026, 9, 20)), ['上星期二的课']);
    expect(notes.on(DateTime(2026, 10, 10)), ['上星期三的课']);
  });

  test('一天可以有不止一条', () {
    expect(_notes().on(DateTime(2026, 10, 3)), ['国庆节放假', '校庆']);
  });

  test('连着的假期每天各算一条', () {
    // 服务端把跨天的事按天切开，中秋这三天各返回一条。
    final notes = _notes();

    for (final day in [25, 26, 27]) {
      expect(notes.on(DateTime(2026, 9, day)), ['中秋节放假']);
    }
  });

  test('查的那天不在区间里，就是没有备注', () {
    final notes = _notes();

    expect(notes.on(DateTime(2026, 12, 25)), isEmpty);
    expect(notes.isEmpty, isFalse);
    expect(const CalendarNotes.empty().isEmpty, isTrue);
  });

  test('时刻部分不影响查得到', () {
    // 课表页拿来查的是「第几周星期几是哪天」算出来的日期，带着零点以外的时刻也
    // 该查得到。
    expect(_notes().on(DateTime(2026, 10, 1, 14, 30)), ['国庆节放假']);
  });

  test('落盘存一轮之后，读出来还是同一批备注', () async {
    // 缓存里存的是接口的原始返回，读出来要再解一遍。没网时表上那些备注全靠这一
    // 条路径。
    final dir = Directory.systemTemp.createTempSync('rucgo-calendar');
    addTearDown(() => dir.deleteSync(recursive: true));
    final cache = JsonCache(dir);
    final key = 'calendar-20260914-20261011';

    await cache.write(
        key, asJsonList(File('test/fixtures/calendar.json').readAsStringSync()));
    final read = await cache.read(key);
    final notes = CalendarNotes.from(parseSchedule(asJsonList(read!.value)));

    expect(notes.on(DateTime(2026, 10, 10)), ['上星期三的课']);
    expect(notes.on(DateTime(2026, 10, 3)), ['国庆节放假', '校庆']);
  });

  test('没有标题的校历条目要抛出来', () {
    // 标不出任何东西的备注等于没有。真出现说明这一类的形状变了，那要看见。
    expect(
      () => CalendarNotes.from(parseSchedule([
        {
          'day': '2026-10-01 00:00:00',
          'events': [
            {
              'beginTime': '2026-10-01 00:00:00',
              'endTime': '2026-10-01 23:59:00',
              'schedule': {
                'title': '',
                'cateGory': {'id': -5, 'name': '校历'},
              },
            },
          ],
        },
      ])),
      throwsA(isA<FormatException>()),
    );
  });
}
