import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/calendar/calendar_diff.dart';
import 'package:rucgo/calendar/calendar_plan.dart';
import 'package:rucgo/calendar/calendar_port.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';

final l10n = lookupL10n(const Locale('zh'));

const _term = Term(code: '20261', name: '2026-2027学年 第一学期');
final _periods = {
  '01': [
    for (final (i, from, to) in [
      (1, 800, 845),
      (2, 855, 940),
      (3, 1000, 1045),
      (4, 1055, 1140),
    ])
      Period(
        index: i,
        name: '第$i节',
        from: Duration(hours: from ~/ 100, minutes: from % 100),
        to: Duration(hours: to ~/ 100, minutes: to % 100),
      ),
  ],
};

CourseTask _course(String code, String name) => CourseTask(
      classCode: code,
      courseCode: code,
      courseName: name,
      className: '${name}01',
      teachers: '张老师',
      department: '',
      campus: '',
      mode: '讲授',
      placement: 'x',
      firstDay: null,
      remark: '',
    );

Meeting _meeting(String code, int weekday, int from, int to, String room, String weeks) => Meeting(
      classCode: code,
      weekday: weekday,
      fromPeriod: from,
      toPeriod: to,
      room: room,
      roomCode: room,
      weeksLabel: '1-${weeks.length}',
      weeks: weeks,
      planCode: '01',
    );

/// 2026-09-07 是第一周的星期一（与真实校历一致）。
final _monday = DateTime(2026, 9, 7);

Timetable _timetable(List<(CourseTask, List<Meeting>)> courses, {Term term = _term, DateTime? monday}) => Timetable(
      term: term,
      courses: [for (final (c, _) in courses) c],
      meetings: [for (final (_, ms) in courses) ...ms],
      periodPlans: _periods,
      firstMonday: monday ?? _monday,
    );

final _dbms = _course('A', '数据库原理');
final _net = _course('B', '计算机网络');

/// 五周的课：数据库周二 1-2 节（每周），网络周三 3-4 节（单周）。
Timetable _base() => _timetable([
      (_dbms, [_meeting('A', 2, 1, 2, '立德101', '11111')]),
      (_net, [_meeting('B', 3, 3, 4, '明德201', '10101')]),
    ]);

CalendarNotes _notes(Map<DateTime, List<String>> byDay) => CalendarNotes(byDay);

final _range = (from: _monday, to: DateTime(2026, 10, 11));

TermAdjustments _adjust(Map<DateTime, List<String>> byDay) =>
    readAdjustments(_notes(byDay), from: _range.from, to: _range.to);

void main() {
  setUpAll(initializeDateFormatting);

  group('展开课表', () {
    test('按周次位图展开，单周的课只在单周', () {
      final events = planCourses(_base(), const TermAdjustments.none(), l10n);
      final dbms = events.where((e) => e.title == '数据库原理').toList();
      final net = events.where((e) => e.title == '计算机网络').toList();
      expect(dbms, hasLength(5));
      expect(net, hasLength(3));
      // 第一周周二 8:00-9:40 北京时间，即 UTC 0:00-1:40。
      expect(dbms.first.start, DateTime.utc(2026, 9, 8, 0, 0));
      expect(dbms.first.end, DateTime.utc(2026, 9, 8, 1, 40));
      expect(dbms.first.location, '立德101');
      expect(dbms.first.notes, contains('张老师'));
      expect(net.map((e) => e.start.day), [9, 23, 7]); // 第一、三、五周的周三
    });

    test('推不出第一周就不展开', () {
      final t = Timetable(
        term: _term,
        courses: [_dbms],
        meetings: [_meeting('A', 2, 1, 2, '立德101', '11111')],
        periodPlans: _periods,
      );
      expect(() => planCourses(t, const TermAdjustments.none(), l10n), throwsStateError);
    });

    test('放假的日子不写课', () {
      final adjust = _adjust({DateTime(2026, 9, 15): ['中秋节放假']});
      final events = planCourses(_base(), adjust, l10n);
      expect(events.where((e) => e.key.contains('2026-09-15')), isEmpty);
      expect(events.where((e) => e.title == '数据库原理'), hasLength(4));
    });
  });

  group('调课', () {
    test('「上星期二的课」取离得最近的、放假的那个星期二', () {
      // 真实校历：9 月 20 日（周日）上星期二的课，10 月 6 日（周二）国庆放假。
      final adjust = _adjust({
        DateTime(2026, 9, 20): ['上星期二的课'],
        for (var d = 1; d <= 7; d++) DateTime(2026, 10, d): ['国庆节放假'],
      });
      expect(adjust.makeups, {DateTime(2026, 9, 20): DateTime(2026, 10, 6)});
      expect(adjust.unreadable, isEmpty);
    });

    test('「上星期三的课」：10 月 10 日补 10 月 7 日', () {
      final adjust = _adjust({
        DateTime(2026, 10, 10): ['上星期三的课'],
        for (var d = 1; d <= 7; d++) DateTime(2026, 10, d): ['国庆节放假'],
      });
      expect(adjust.makeups, {DateTime(2026, 10, 10): DateTime(2026, 10, 7)});
    });

    test('附近没有放假的同星期日子，取同一周的那天', () {
      final adjust = _adjust({DateTime(2026, 9, 19): ['上周一的课']});
      expect(adjust.makeups, {DateTime(2026, 9, 19): DateTime(2026, 9, 14)});
    });

    test('写了日期的照日期，括号里的星期对不上就不认', () {
      final adjust = _adjust({
        DateTime(2026, 9, 20): ['上10月6日（星期二）的课'],
        DateTime(2026, 9, 27): ['上10月7日的课'],
        DateTime(2026, 10, 10): ['上10月8日（星期三）的课'], // 10 月 8 日是星期四
      });
      expect(adjust.makeups, {
        DateTime(2026, 9, 20): DateTime(2026, 10, 6),
        DateTime(2026, 9, 27): DateTime(2026, 10, 7),
      });
      expect(adjust.unreadable.single.day, DateTime(2026, 10, 10));
    });

    test('读不懂的调课说出来，与调课无关的校历不管', () {
      final adjust = _adjust({
        DateTime(2026, 9, 21): ['调课安排另行通知'],
        DateTime(2026, 9, 22): ['校庆'],
        DateTime(2026, 9, 23): ['新生运动会'],
      });
      expect(adjust.makeups, isEmpty);
      expect(adjust.unreadable.map((u) => u.title), ['调课安排另行通知']);
    });

    test('真实校历：9 月 20 日补 10 月 6 日，10 月 10 日补 10 月 7 日', () {
      final notes = CalendarNotes.from(
          parseSchedule(asJsonList(File('test/fixtures/term_calendar.json').readAsStringSync())));
      final adjust = readAdjustments(notes, from: _monday, to: DateTime(2027, 1, 10));
      expect(adjust.makeups, {
        DateTime(2026, 9, 20): DateTime(2026, 10, 6),
        DateTime(2026, 10, 10): DateTime(2026, 10, 7),
      });
      expect(adjust.unreadable, isEmpty);
      expect(adjust.holidays, containsAll([DateTime(2026, 9, 25), DateTime(2026, 10, 1), DateTime(2026, 10, 7)]));
    });

    test('被替换那天在课表里空出来的一周：前后两周都上的课照样补到调课日', () {
      // 研究生课表的真实写法：周二的课「1-4,6-16周」，第 5 周（10 月 6 日国庆）空着。
      final t = _timetable([
        (_dbms, [_meeting('A', 2, 1, 2, '立德101', '1111011')]),
        // 只上到第 4 周的课，第 5 周空着不是因为放假，不补。
        (_net, [_meeting('B', 2, 3, 4, '明德201', '1111000')]),
      ]);
      final adjust = _adjust({
        DateTime(2026, 9, 20): ['上星期二的课'],
        for (var d = 1; d <= 7; d++) DateTime(2026, 10, d): ['国庆节放假'],
      });
      final sunday = planCourses(t, adjust, l10n).where((e) => e.key.contains('2026-09-20')).toList();
      expect(sunday.map((e) => e.title), ['数据库原理']);
    });

    test('同一天两条调课说法，不知道照哪一条', () {
      final adjust = _adjust({DateTime(2026, 9, 20): ['上星期二的课', '上星期三的课']});
      expect(adjust.makeups, isEmpty);
      expect(adjust.unreadable, hasLength(1));
    });

    test('调课那天写被替换那天的课，被替换的那天放假不写', () {
      final adjust = _adjust({
        DateTime(2026, 9, 20): ['上星期二的课'],
        DateTime(2026, 10, 6): ['国庆节放假'],
      });
      final events = planCourses(_base(), adjust, l10n);
      final sunday = events.where((e) => e.key.contains('2026-09-20')).single;
      expect(sunday.title, '数据库原理');
      expect(sunday.start, DateTime.utc(2026, 9, 20, 0, 0));
      expect(sunday.notes, startsWith('调课：上10月6日周二的课'));
      expect(events.where((e) => e.key.contains('2026-10-06')), isEmpty);
    });
  });

  group('考试', () {
    final fixture = asJsonObject(File('test/fixtures/undergraduate_exams.json').readAsStringSync());
    final batch = parseExamBatches(asJsonObject(fixture['batches']), '2026-2027-1').first;
    final exams = parseExams(asJsonObject(fixture['filledTable']));

    test('时间、考场、座位号写进去', () {
      final plan = planExams([(batch, exams)], l10n);
      expect(plan.unreadable, isEmpty);
      final ds = plan.events.firstWhere((e) => e.title == '数据结构考试（08:00 开考）');
      expect(ds.start, DateTime.utc(2027, 1, 5, 0, 0));
      // 学校没给结束时间：占到中午，备注里说清楚。
      expect(ds.end, DateTime.utc(2027, 1, 5, 4, 0));
      expect(ds.notes, contains('学校未公布结束时间，按半天预留'));
      expect(ds.location, '公共教学二楼2101');
      expect(ds.notes, contains('座位号 12'));
      // 还没排考场的那场没有地点。
      expect(plan.events.firstWhere((e) => e.title == '大学英语考试（14:00 开考）').location, isNull);
    });

    test('时间读不懂的那场不写，记下来', () {
      final odd = Exam(
        course: '数据结构',
        time: '第十九周星期二 上午',
        session: '第一周上午',
        weekday: 2,
        room: null,
        seat: null,
        className: '数据结构01班',
        conflict: false,
      );
      final plan = planExams([
        (batch, [odd])
      ], l10n);
      expect(plan.events, isEmpty);
      expect(plan.unreadable.single.course, '数据结构');
    });
  });

  group('差量', () {
    late FakeCalendar device;
    late MemoryPrefs prefs;
    late CalendarSync sync;

    setUp(() async {
      device = FakeCalendar();
      prefs = MemoryPrefs();
      sync = CalendarSync(port: device, prefs: prefs);
      await sync.setOn(true);
    });

    Future<void> courses(Timetable t, [TermAdjustments a = const TermAdjustments.none()]) =>
        sync.apply(CalendarScope.courses, planCourses(t, a, l10n), l10n: l10n);

    test('第一次全部写进专用日历', () async {
      await courses(_base());
      expect(device.calendars.values.single, 'RUCGo 课表');
      expect(device.events, hasLength(8));
    });

    test('重复同步不动日历', () async {
      await courses(_base());
      final ids = {...device.events.keys};
      device.writes = 0;
      await courses(_base());
      await courses(_base());
      expect(device.writes, 0);
      expect(device.events.keys.toSet(), ids);
    });

    test('改课：换了教室的那几次原地更新，编号不变', () async {
      await courses(_base());
      final before = {for (final e in device.events.entries) e.value.event.key: e.key};
      device.writes = 0;
      await courses(_timetable([
        (_dbms, [_meeting('A', 2, 1, 2, '立德303', '11111')]),
        (_net, [_meeting('B', 3, 3, 4, '明德201', '10101')]),
      ]));
      expect(device.writes, 5);
      expect(device.events, hasLength(8));
      for (final e in device.events.entries) {
        expect(before[e.value.event.key], e.key);
      }
      expect(device.all.where((e) => e.title == '数据库原理').map((e) => e.location).toSet(), {'立德303'});
    });

    test('改课：换了时间的删旧加新，不留重复', () async {
      await courses(_base());
      await courses(_timetable([
        (_dbms, [_meeting('A', 4, 3, 4, '立德101', '11111')]),
        (_net, [_meeting('B', 3, 3, 4, '明德201', '10101')]),
      ]));
      final dbms = device.all.where((e) => e.title == '数据库原理').toList();
      expect(dbms, hasLength(5));
      expect(dbms.every((e) => e.start.weekday == DateTime.thursday), isTrue);
      expect(device.events, hasLength(8));
    });

    test('删课：退掉的课从日历里删掉', () async {
      await courses(_base());
      await courses(_timetable([
        (_net, [_meeting('B', 3, 3, 4, '明德201', '10101')]),
      ]));
      expect(device.all.map((e) => e.title).toSet(), {'计算机网络'});
      expect(device.events, hasLength(3));
    });

    test('换学期：上学期的全部换成这学期的', () async {
      await courses(_base());
      const next = Term(code: '20262', name: '2026-2027学年 第二学期');
      await courses(_timetable([
        (_course('C', '分布式系统'), [_meeting('C', 1, 1, 2, '理工楼1', '11')]),
      ], term: next, monday: DateTime(2027, 2, 22)));
      expect(device.all.map((e) => e.title).toSet(), {'分布式系统'});
      expect(device.events, hasLength(2));
      expect(device.all.every((e) => e.key.contains('20262')), isTrue);
    });

    test('记录丢了（清了 App 数据），日历还在：对齐而不重复', () async {
      await courses(_base());
      final fresh = CalendarSync(port: device, prefs: MemoryPrefs()..values[CalendarKeys.on] = true);
      await fresh.apply(CalendarScope.courses, planCourses(_base(), const TermAdjustments.none(), l10n), l10n: l10n);
      expect(device.calendars, hasLength(1));
      expect(device.events, hasLength(8));
      expect(device.all.map((e) => e.key).toSet(), hasLength(8));
    });

    test('用户在日历应用里删掉的几条，下次补上', () async {
      await courses(_base());
      device.events.remove(device.events.keys.first);
      await courses(_base());
      expect(device.events, hasLength(8));
    });

    test('写到一半失败：下次同步删掉没记下的那些重来，不重复', () async {
      device.failOnCreate = 4;
      await expectLater(courses(_base()), throwsStateError);
      expect(device.events, hasLength(3));
      device.failOnCreate = null;
      await courses(_base());
      expect(device.events, hasLength(8));
      expect(device.all.map((e) => e.key).toSet(), hasLength(8));
    });

    test('两次同步同时开始，按先后做，不重复', () async {
      await Future.wait([courses(_base()), courses(_base()), courses(_base())]);
      expect(device.events, hasLength(8));
    });

    test('考试与课表各管各的：关掉考试只删考试', () async {
      final fixture = asJsonObject(File('test/fixtures/undergraduate_exams.json').readAsStringSync());
      final batch = parseExamBatches(asJsonObject(fixture['batches']), '2026-2027-1').first;
      final exams = planExams([(batch, parseExams(asJsonObject(fixture['filledTable'])))], l10n);
      await courses(_base());
      await sync.apply(CalendarScope.exams, exams.events, l10n: l10n);
      expect(device.events, hasLength(8 + exams.events.length));
      await sync.apply(CalendarScope.exams, const [], l10n: l10n);
      expect(device.events, hasLength(8));
      expect(device.all.every((e) => e.key.startsWith('course:')), isTrue);
    });

    test('读不懂的考试，日历里已有的那条不删', () async {
      final key = '${CalendarScope.exams.prefix}b:数据结构01班';
      final exam = PlannedEvent(
          key: key, title: '数据结构考试', location: null, notes: '', start: DateTime.utc(2027), end: DateTime.utc(2027, 1, 1, 2));
      await sync.apply(CalendarScope.exams, [exam], l10n: l10n);
      await sync.apply(CalendarScope.exams, const [], keep: {key}, l10n: l10n);
      expect(device.all.single.key, key);
    });

    test('关掉同步：整个日历删掉；之后排到的同步不再建回来', () async {
      await courses(_base());
      await sync.setOn(false);
      final removing = sync.removeCalendar();
      final queued = courses(_base());
      await Future.wait([removing, queued]);
      expect(device.calendars, isEmpty);
      expect(device.events, isEmpty);
      expect(prefs.values.containsKey(CalendarKeys.records), isFalse);
    });

    test('没有权限时不写，报出来', () async {
      device.granted = CalendarAccess.denied;
      await expectLater(courses(_base()), throwsA(isA<CalendarAccessDenied>()));
      expect(device.calendars, isEmpty);
    });

    test('记录以 JSON 存着，能读回来', () async {
      await courses(_base());
      final json = jsonDecode(prefs.values[CalendarKeys.records] as String) as Map;
      expect(json, hasLength(8));
      expect(SyncedEvent.fromJson(json.values.first).eventId, startsWith('ev'));
    });
  });

  test('一次同步里同一个键出现两次是错', () {
    final e = PlannedEvent(key: 'course:x', title: 't', location: null, notes: '', start: DateTime.utc(2026), end: DateTime.utc(2026));
    expect(
      () => diffCalendar(scope: CalendarScope.courses, planned: [e, e], records: const {}, onDevice: const {}),
      throwsStateError,
    );
  });
}
