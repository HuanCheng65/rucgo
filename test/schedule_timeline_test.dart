import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/l10n/l10n_zh.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/agenda/agenda_format.dart';
import 'package:rucgo/ui/timetable/day_row.dart';
import 'package:rucgo/ui/timetable/schedule_plan.dart';
import 'package:rucgo/ui/timetable/schedule_timeline.dart';

import 'support/schedule.dart';

/// 与 [timetable_test.dart] 同一份真实返回（姓名与课程名已换成占位符）。
Timetable _timetable() => Timetable.fromJson(
      timetableBody(asJsonObject(File('test/fixtures/timetable.json').readAsStringSync())),
      const Term(code: '20261', name: '2026-2027学年 第一学期'),
    );

CalendarNotes _notes(Map<DateTime, String> days) => CalendarNotes.from([
      for (final MapEntry(:key, :value) in days.entries)
        ScheduleDay(day: key, events: [
          ScheduleEvent(title: value, location: '', note: '', category: '', categoryId: CalendarNotes.category, from: key, to: key),
        ]),
    ]);

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Widget _app(Widget body) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(body: body),
    );

final _line = GlobalKey<ScheduleTimelineState>();
final _week = ValueNotifier(0);
final _away = ValueNotifier(false);

Future<List<(DateTime, DateTime)>> _pump(WidgetTester tester, SchedulePlan plan, DateTime now,
    {int? week, Widget notice = const SizedBox.shrink(), Widget? intro}) async {
  _phone(tester);
  final added = <(DateTime, DateTime)>[];
  final controller = ScrollController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(_app(ScheduleTimeline(
    key: _line,
    plan: plan,
    now: now,
    controller: controller,
    notice: notice,
    intro: intro,
    onAdd: (_, from, to) => added.add((from, to)),
    onSettled: (_) {},
    week: _week,
    away: _away,
    initialWeek: week,
  )));
  await tester.pumpAndSettle();
  return added;
}

Finder _row(DateTime day) => find.byWidgetPredicate((w) => w is DayRow && w.day == day);
Finder _in(DateTime day, String text) => find.descendant(of: _row(day), matching: find.text(text));
double _top(WidgetTester tester, DateTime day) => tester.getTopLeft(_row(day)).dy;

void main() {
  final timetable = _timetable();
  final monday = timetable.firstMonday!;
  DateTime day(int week, int weekday) => addDays(monday, (week - 1) * 7 + weekday - 1);
  AgendaEvent event(String title, DateTime start, DateTime end, {bool endKnown = true, EventKind kind = EventKind.other}) =>
      AgendaEvent(id: title, title: title, source: AgendaSource.personal, kind: kind, start: start, end: end, endKnown: endKnown);

  testWidgets('一周的课各在自己那一天、那一栏', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_app(SingleChildScrollView(child: weekOf(planOf(timetable), 1))));
    for (final name in ['计算机网络', '学术写作', '分布式系统', '科学技术哲学', '思想政治理论', '数据库原理']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // 思想政治理论第 1–4 节，数据库原理第 7–9 节，同在星期四。
    final morning = tester.getRect(_in(day(1, 4), '思想政治理论'));
    final afternoon = tester.getRect(_in(day(1, 4), '数据库原理'));
    expect(morning.right, lessThan(afternoon.left));
    expect(morning.top, closeTo(afternoon.top, 0.5));
  });

  testWidgets('有没有安排，日期都是同一个写法、同一个位置', (tester) async {
    _phone(tester);
    final plan = planOf(timetable);
    expect(plan.freeOn(day(1, 4)), isFalse);
    expect(plan.freeOn(day(1, 6)), isTrue);
    await tester.pumpWidget(_app(SingleChildScrollView(child: weekOf(plan, 1))));
    (Offset, Offset) at(DateTime d) => (
      tester.getCenter(_in(d, weekdayName(L10nZh(), d.weekday))) - tester.getTopLeft(_row(d)),
      tester.getCenter(_in(d, '${d.day}')) - tester.getTopLeft(_row(d)),
    );
    final (busy, free) = (at(day(1, 4)), at(day(1, 6)));
    expect((busy.$1 - free.$1).distance, lessThan(0.5));
    expect((busy.$2 - free.$2).distance, lessThan(0.5));
    Color ink(DateTime d) => tester.widget<Text>(_in(d, '${d.day}')).style!.color!;
    expect(ink(day(1, 4)), RucColors.light.textPrimary);
    expect(ink(day(1, 6)), RucColors.light.textTertiary);
  });

  testWidgets('课上到第几周就排到第几周', (tester) async {
    _phone(tester);
    // 学术写作与科学技术哲学都是 1-8 周，思想政治理论是 1-9 周。
    await tester.pumpWidget(_app(SingleChildScrollView(child: weekOf(planOf(timetable), 9))));
    expect(find.text('思想政治理论'), findsOneWidget);
    expect(find.text('学术写作'), findsNothing);
    expect(find.text('科学技术哲学'), findsNothing);
  });

  testWidgets('长课名、长教室写全，不截断', (tester) async {
    _phone(tester);
    final d = day(1, 6);
    const title = '习近平新时代中国特色社会主义思想概论与实践';
    final plan = planOf(timetable, events: [
      AgendaEvent(
          id: 'x', title: title, source: AgendaSource.personal, kind: EventKind.other, place: '公共教学三楼 3104 报告厅',
          start: d.add(const Duration(hours: 8)), end: d.add(const Duration(hours: 9))),
    ]);
    await tester.pumpWidget(_app(SingleChildScrollView(child: weekOf(plan, 1))));
    for (final t in tester.renderObjectList(find.descendant(of: _row(d), matching: find.byType(RichText)))) {
      expect((t as dynamic).didExceedMaxLines, isFalse);
    }
    expect(tester.takeException(), isNull);
  });

  test('整周都有的备注只写在标题旁，单独几天的写在那天', () {
    final plan = planOf(timetable, notes: _notes({
      for (var d = 1; d <= 5; d++) day(3, d): '考试周',
      day(5, 6): '上星期三的课',
    }));
    expect(plan.weekNotes(3), ['考试周']);
    expect(plan.notesOn(day(3, 2)), isEmpty);
    expect(plan.weekNotes(5), isEmpty);
    expect(plan.notesOn(day(5, 6)), ['上星期三的课']);
  });

  // 2026-12-24 真机：位图三十位，学期面板画到了第 30 周。
  test('一学期到放假为止，不照位图的长度', () {
    expect(timetable.weekCount, 30);
    expect(teachingWeeksOf(timetable, const CalendarNotes.empty()), 16);
    final exams = {for (var w = 17; w <= 18; w++) for (var d = 1; d <= 5; d++) day(w, d): '考试周'};
    expect(teachingWeeksOf(timetable, _notes(exams)), 18);
    expect(teachingWeeksOf(timetable, _notes({...exams, day(19, 1): '学生寒假开始'})), 18);
    expect(teachingWeeksOf(timetable, _notes({...exams, day(19, 6): '学生寒假开始'})), 19);
  });

  test('点空处默认的时间：避开已有的安排', () {
    final d = day(1, 6);
    DateTime at(int h, [int m = 0]) => DateTime(d.year, d.month, d.day, h, m);
    final plan = planOf(timetable, events: [event('排练', at(14), at(16))]);
    expect(plan.slotIn(d, DayPart.morning), (at(8), at(9, 30)));
    expect(plan.slotIn(d, DayPart.afternoon), (at(16), at(17, 30)));
  });

  test('跨零点的两天都有；什么都没有的周认得出', () {
    final plan = planOf(timetable,
        events: [event('通宵', day(1, 6).add(const Duration(hours: 22)), day(1, 7).add(const Duration(hours: 6)))]);
    expect(plan.timedOn(day(1, 6)).single.title, '通宵');
    expect(plan.timedOn(day(1, 7)).single.title, '通宵');
    expect(plan.blankWeek(1), isFalse);
    expect(plan.blankWeek(plan.weeks), isTrue);
  });

  testWidgets('打开就在今天，今天展开着；往回滚标题跟着变', (tester) async {
    final today = day(6, 4);
    await _pump(tester, planOf(timetable), today.add(const Duration(hours: 9)));
    expect(_week.value, 6);
    expect(_away.value, isFalse);
    expect(_top(tester, today), inInclusiveRange(barHeight, 140));
    expect(find.byKey(const ValueKey('now-line')), findsOneWidget);

    await tester.fling(find.byType(CustomScrollView), const Offset(0, 600), 4000);
    await tester.pumpAndSettle();
    expect(_week.value, lessThan(6));
    expect(_away.value, isTrue);

    _line.currentState!.goToday();
    await tester.pumpAndSettle();
    expect(_week.value, 6);
    expect(_top(tester, today), inInclusiveRange(barHeight, 140));
  });

  testWidgets('展开今天以前的某一天，点的那一行自始至终不动', (tester) async {
    final today = day(6, 4);
    await _pump(tester, planOf(timetable), today.add(const Duration(hours: 9)));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();
    final d = day(6, 1);
    final at = _top(tester, d), height = tester.getSize(_row(d)).height;
    for (final taller in [true, false]) {
      await tester.tap(_in(d, '${d.day}'));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(_top(tester, d), closeTo(at, 0.5));
      }
      await tester.pumpAndSettle();
      expect(tester.getSize(_row(d)).height, taller ? greaterThan(height) : closeTo(height, 0.5));
    }
  });

  testWidgets('去某一周：那一周的标题在最上面', (tester) async {
    await _pump(tester, planOf(timetable), day(6, 4));
    for (final week in [1, 9, 2]) {
      _line.currentState!.goWeek(week);
      await tester.pumpAndSettle();
      expect(_week.value, week);
      expect(_top(tester, day(week, 1)), lessThan(260));
    }
  });

  testWidgets('今天不在这学期：停在第一周，不出「今天」', (tester) async {
    await _pump(tester, planOf(timetable), addDays(monday, -40));
    expect(_week.value, 1);
    expect(_away.value, isFalse);
    expect(find.text('第 1 周', findRichText: true).evaluate().isNotEmpty ||
        find.textContaining('第 1 周', findRichText: true).evaluate().isNotEmpty, isTrue);
  });

  testWidgets('对不上日期的课表：只写第几周、星期几，不写日期，也没有今天', (tester) async {
    await _pump(tester, planOf(timetable, dated: false), day(6, 4));
    expect(_week.value, 1);
    expect(_away.value, isFalse);
    expect(_in(day(1, 1), '周一'), findsOneWidget);
    expect(_in(day(1, 1), '${day(1, 1).day}'), findsNothing);
    expect(find.text('第 1 周', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没取到的说明写在今天那一行里，不把一周断开', (tester) async {
    final today = day(6, 4);
    await _pump(tester, planOf(timetable), today, notice: const Text('考试安排加载失败'));
    expect(_in(today, '考试安排加载失败'), findsOneWidget);
    expect(find.text('考试安排加载失败'), findsOneWidget);
  });

  testWidgets('整个学期没有课表：说明在最前面，打开从那里看起', (tester) async {
    await _pump(tester, planOf(timetable), day(1, 4), intro: const Text('本学期没有课表'));
    final said = tester.getTopLeft(find.text('本学期没有课表')).dy;
    expect(said, greaterThan(barHeight));
    expect(said, lessThan(_top(tester, day(1, 1))));
    expect(_row(day(1, 4)), findsOneWidget);
  });

  testWidgets('点空处先摆出加号，再点才添加；点别处收掉', (tester) async {
    final added = await _pump(tester, planOf(timetable), day(1, 1));
    final d = day(1, 6);
    await tester.ensureVisible(_row(d));
    await tester.pumpAndSettle();
    final row = tester.getRect(_row(d));
    final afternoon = Offset(row.left + 48 + (row.width - 48) / 2, row.center.dy);
    await tester.tapAt(afternoon);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('添加日程'), findsOneWidget);
    expect(added, isEmpty);
    await tester.tapAt(afternoon + const Offset(-110, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    // 淡掉的途中还画着。
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.add_rounded), findsNothing);
    expect(find.bySemanticsLabel('添加日程'), findsNothing);
    await tester.tapAt(afternoon);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('添加日程'));
    expect(added.single.$1, d.add(const Duration(hours: 14)));
  });

  testWidgets('只知道几点开考的：块里、展开以后都不写结束', (tester) async {
    _phone(tester);
    final d = day(1, 6);
    final plan = planOf(timetable, events: [
      event('期末考', d.add(const Duration(hours: 8)), d.add(const Duration(hours: 12)), endKnown: false, kind: EventKind.exam),
    ]);
    for (final open in [false, true]) {
      await tester.pumpWidget(_app(SingleChildScrollView(
          child: weekOf(plan, 1, open: open, now: d.add(const Duration(hours: 9))))));
      expect(find.descendant(of: _row(d), matching: find.textContaining('开考', findRichText: true)), findsWidgets);
      expect(find.descendant(of: _row(d), matching: find.textContaining('12:00', findRichText: true)), findsNothing);
      expect(find.descendant(of: _row(d), matching: find.textContaining('后结束', findRichText: true)), findsNothing);
    }
  });

  testWidgets('连着没有安排的周合成一项，点开才列日子', (tester) async {
    final plan = planOf(timetable);
    await _pump(tester, plan, day(1, 1));
    _line.currentState!.goWeek(plan.weeks);
    await tester.pumpAndSettle();
    expect(_row(addDays(plan.lastDay, 0)), findsNothing);
    await tester.tap(find.text('无安排').last);
    await tester.pumpAndSettle();
    expect(find.byType(DayRow), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
