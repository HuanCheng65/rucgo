import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/timetable/timetable_page.dart';

/// 表的几何是这一页最容易错、又最难一眼看出来的地方：一块课画在第几行、占几行，
/// 全靠 `节次 → 像素` 那一次换算。错一行的表看起来完全正常。所以这里量的是**位置
/// 与高度**，不只是「课名出现了」。
///
/// 用的是与 [timetable_test.dart] 同一份真实返回（姓名与课程名已换成占位符）。
Timetable _timetable() => Timetable.fromJson(
      timetableBody(
          asJsonObject(File('test/fixtures/timetable.json').readAsStringSync())),
      const Term(code: '20261', name: '2026-2027学年 第一学期'),
    );

Widget _host(Widget child) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

/// 一块课在表上的外框。课名文字外面最近的那个 [InkWell] 就是它。
Rect _block(WidgetTester tester, String course) {
  final inkwell = find
      .ancestor(of: find.text(course), matching: find.byType(InkWell))
      .first;
  return Rect.fromLTWH(
    tester.getTopLeft(inkwell).dx,
    tester.getTopLeft(inkwell).dy,
    tester.getSize(inkwell).width,
    tester.getSize(inkwell).height,
  );
}

/// 按真机的窄屏来量。
///
/// 测试默认的画布是 800×600，一列有一百五十像素宽，什么都放得下——而真机上一列
/// 只有六十几像素，课名放不下的问题只在那个宽度上才露出来。
Future<void> _pump(WidgetTester tester, int week,
    {CalendarNotes notes = const CalendarNotes.empty(),
    void Function(int)? onWeek,
    DateTime? now}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  final timetable = _timetable();
  await tester.pumpWidget(_host(
    TimetableGrid(
      timetable: timetable,
      tints: const CourseTints.empty().reconcile(
        [for (final course in timetable.courses) course.classCode],
        slotCount: CoursePalette.count,
      ),
      notes: notes,
      week: week,
      now: now,
      onWeek: onWeek ?? (_) {},
      onTap: (_) {},
    ),
  ));
  // 同一棵树里换周时，新的一周是滑进来的，等它落定。
  await tester.pumpAndSettle();
}

/// 能真的翻周的表：上面一行写着第几周，点它往后翻一周。
Future<void> _pumpPager(WidgetTester tester, int week) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  final timetable = _timetable();
  await tester.pumpWidget(_host(StatefulBuilder(
    builder: (context, setState) => Column(children: [
      TextButton(onPressed: () => setState(() => week++), child: Text('第$week周')),
      TimetableGrid(
        timetable: timetable,
        tints: const CourseTints.empty().reconcile(
          [for (final course in timetable.courses) course.classCode],
          slotCount: CoursePalette.count,
        ),
        notes: _notes(),
        week: week,
        onWeek: (to) => setState(() => week = to),
        onTap: (_) {},
      ),
    ]),
  )));
  await tester.pumpAndSettle();
}

/// 与课表同一学期的真实校历，见 [calendar_notes_test.dart]。
CalendarNotes _notes() => CalendarNotes.from(parseSchedule(
    asJsonList(File('test/fixtures/calendar.json').readAsStringSync())));

/// 这段文字有没有被截掉。
///
/// **`find.text` 认的是 widget 上的字符串，不是画出来的那些字**：设了省略号的
/// `Text` 截断时不报错、不抛异常，`find.text` 照样找得到整句。要问渲染层。
/// 一列有多宽：相邻两个星期名中心之间的距离。
double _columnWidth(WidgetTester tester) =>
    tester.getCenter(find.text('周二')).dx - tester.getCenter(find.text('周一')).dx;

/// 同一句话可能出现在好几列上（国庆连着放七天），有一列印不全就算截断。
bool _clipped(WidgetTester tester, String text) => tester
    .renderObjectList<RenderParagraph>(find.text(text))
    .any((paragraph) => paragraph.didExceedMaxLines);

void main() {
  testWidgets('第一周该出现的课都出现了', (tester) async {
    await _pump(tester, 1);

    for (final course in [
      '计算机网络',
      '学术写作',
      '分布式系统',
      '科学技术哲学',
      '思想政治理论',
      '数据库原理',
    ]) {
      expect(find.text(course), findsOneWidget, reason: course);
    }
  });

  testWidgets('课上到第几周就画到第几周', (tester) async {
    // 学术写作与科学技术哲学都是 1-8 周，思想政治理论是 1-9 周。第 9 周应当只剩
    // 后者——这正是位图起作用的地方。
    await _pump(tester, 9);

    expect(find.text('思想政治理论'), findsOneWidget);
    expect(find.text('学术写作'), findsNothing);
    expect(find.text('科学技术哲学'), findsNothing);
  });

  testWidgets('连堂几节就占几行', (tester) async {
    await _pump(tester, 1);

    // 计算机网络第 7–9 节，三行；学术写作第 11–12 节，两行。高度之比必须是 3:2，
    // 而不是两块一样高。
    final three = _block(tester, '计算机网络').height;
    final two = _block(tester, '学术写作').height;

    expect(three, greaterThan(two));
    expect((three + 2) / (two + 2), closeTo(1.5, 0.01));
  });

  testWidgets('块落在它自己那一行上', (tester) async {
    await _pump(tester, 1);

    // 思想政治理论第 1–4 节，数据库原理第 7–9 节，同在星期四。前者的底边必须在
    // 后者的顶边之上：错一行的表看起来完全正常，只是每一格都不对。
    final morning = _block(tester, '思想政治理论');
    final afternoon = _block(tester, '数据库原理');

    expect(morning.bottom, lessThan(afternoon.top));
    expect(morning.left, closeTo(afternoon.left, 0.5), reason: '同在星期四这一列');
  });

  testWidgets('同一天的两门课分在各自那一列', (tester) async {
    await _pump(tester, 1);

    // 星期一的计算机网络在星期二的分布式系统左边。列错位会让人在错误的一天去上课。
    expect(_block(tester, '计算机网络').left,
        lessThan(_block(tester, '分布式系统').left));
  });

  testWidgets('没有周末课就不画周末两列', (tester) async {
    await _pump(tester, 1);

    // 手机上一列不到七十像素，为两列常年空着的格子再挤一次，每个格子都放不下课名。
    expect(find.text('周五'), findsOneWidget);
    expect(find.text('周六'), findsNothing);
    expect(find.text('周日'), findsNothing);
  });

  testWidgets('有校历备注的那天必须有自己那一列', (tester) async {
    // 10 月 10 日是星期六，课表那边一节课都没有，校历上写着「上星期三的课」。
    // 按有没有课来决定画哪几列的话，这一条——整套备注里最要紧的一条——正好落在
    // 一列不存在的地方。
    await _pump(tester, 5, notes: _notes());

    expect(find.text('周六'), findsOneWidget);
    expect(find.text('上星期三的课'), findsOneWidget);
  });

  testWidgets('没有备注的那周不多出一列', (tester) async {
    // 列宽是按列数分的。为一条不在这一周的备注常年留着周六，每一格都要窄一截。
    await _pump(tester, 1, notes: _notes());

    expect(find.text('周六'), findsNothing);
  });

  testWidgets('列宽不随这一周有几列变化', (tester) async {
    // 按列数均分的话，有周末备注的那几周一翻过去整张表就重排一次，同一学期的
    // 课表每周宽窄不同。
    await _pump(tester, 1, notes: _notes());
    final five = _columnWidth(tester);

    await _pump(tester, 5, notes: _notes());
    final six = _columnWidth(tester);

    expect(find.text('周六'), findsOneWidget, reason: '第 5 周该多出一列');
    expect(six, closeTo(five, 0.5));
  });

  testWidgets('周一到周五铺满一屏，多出来的日子挂在右边', (tester) async {
    await _pump(tester, 5, notes: _notes());
    final screen = tester.view.physicalSize.width / tester.view.devicePixelRatio;

    expect(tester.getCenter(find.text('周五')).dx, lessThan(screen));
    expect(tester.getCenter(find.text('周六')).dx, greaterThan(screen),
        reason: '周六要在屏幕外，滑过去才看得到');
  });

  testWidgets('横向滑动时节次那一列不跟着走', (tester) async {
    // 把节次那一列也滑走的话，右边那几列就成了没有刻度的方块。
    await _pump(tester, 5, notes: _notes());
    final gutter = find.byKey(const ValueKey('timetable-gutter'));
    final clock = tester.getTopLeft(gutter);
    final saturday = tester.getCenter(find.text('周六')).dx;

    await tester.drag(find.text('周四'), const Offset(-120, 0));
    await tester.pumpAndSettle();

    expect(tester.getCenter(find.text('周六')).dx, lessThan(saturday - 50));
    expect(tester.getTopLeft(gutter), clock);
  });

  testWidgets('先把右边的日子拉进来，余量才算翻页', (tester) async {
    // 一次拖动落在两段上：先填满横向那一段，剩下的才推下一周。第 5 周只多出一列，
    // 拉六十几像素就到头，余量不够翻页就弹回去，而拉进来的那一列要留在原地。
    final asked = <int>[];
    await _pump(tester, 5, notes: _notes(), onWeek: asked.add);
    final saturday = tester.getCenter(find.text('周六')).dx;

    await tester.drag(find.text('周四'), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(asked, isEmpty, reason: '这一下只够把周六拉进来');
    expect(tester.getCenter(find.text('周六')).dx, lessThan(saturday - 50),
        reason: '弹回去的只是翻页那一段，拉进来的列不该跟着退回');

    await tester.drag(find.text('周四'), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(asked, [6]);
  });

  testWidgets('没有周末列的那一周，一下就翻过去', (tester) async {
    // 第 6 周样本里没有校历备注，也没有周末课，五列正好铺满，没有可滚的余量。
    // 手感要与有周末列的那些周一致：拉到头就翻，只是它一开始就在头上。
    final asked = <int>[];
    await _pump(tester, 6, notes: _notes(), onWeek: asked.add);
    expect(find.text('周六'), findsNothing, reason: '这一周该只有五列');

    await tester.drag(find.text('周四'), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(asked, [7]);

    await tester.drag(find.text('周四'), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(asked, [7, 5]);
  });

  testWidgets('翻过去只滑一遍，格子的上边沿不跳', (tester) async {
    // 内测录屏（2026-12-24）：手指翻过去、表已经停稳，周次一换又从旁边滑进来一遍；
    // 两周的校历备注高低不同，落定时整张表还上下错一截。
    await _pumpPager(tester, 3);
    final heads = <double>[];
    final tops = <double>[];
    void look() {
      // 第 4 周的星期一是 28 日。没露出来时不记。
      final monday = find.text('9/28');
      if (monday.evaluate().isNotEmpty) heads.add(tester.getCenter(monday).dx);
      tops.add(tester.getTopLeft(find.byKey(const ValueKey('timetable-gutter'))).dy);
    }

    look();
    final before = tops.last;
    final finger = await tester.startGesture(tester.getCenter(find.text('周四')));
    for (var i = 0; i < 13; i++) {
      await finger.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
      look();
    }
    await finger.up();
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      look();
    }

    expect(find.text('第4周'), findsOneWidget);
    expect(heads.length, greaterThan(20));
    for (var i = 1; i < heads.length; i++) {
      expect(heads[i], lessThanOrEqualTo(heads[i - 1] + 1), reason: '第 $i 帧往回跳了');
    }
    expect((tops.last - before).abs(), greaterThan(4), reason: '两周的表头要不一样高，才测得出跳没跳');
    for (var i = 1; i < tops.length; i++) {
      expect((tops[i] - tops[i - 1]).abs(), lessThan(4), reason: '第 $i 帧上下跳了');
    }
  });

  testWidgets('点箭头换周照样滑过去', (tester) async {
    await _pumpPager(tester, 3);
    await tester.tap(find.text('第3周'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('9/21'), findsOneWidget, reason: '原来那一周还没走完');
    expect(find.text('9/28'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('9/21'), findsNothing);
  });

  testWidgets('甩一下也只翻一页', (tester) async {
    // 一次拖动只落在一页上，甩多快都一样。实机上曾经一划翻掉三周。
    final asked = <int>[];
    await _pump(tester, 6, notes: _notes(), onWeek: asked.add);

    await tester.fling(find.text('周四'), const Offset(-400, 0), 1200);
    await tester.pumpAndSettle();

    expect(asked, [7]);
  });

  testWidgets('备注在窄列里也印得完整', (tester) async {
    // 一列不到七十像素。放不下就只剩「国庆节放…」，而被截掉的那半句没有别的地方
    // 可看——表上没有能点开的详情。
    await _pump(tester, 4, notes: _notes());

    expect(_clipped(tester, '国庆节放假'), isFalse);
    // 10 月 3 日一天两条，接在一起印。
    expect(_clipped(tester, '国庆节放假 · 校庆'), isFalse);
  });

  testWidgets('本学期最长的那条也放得下', (tester) async {
    // 2027 年 1 月 6 日：学位评定委员会会议撞上考试周，接起来十三个字，是这学期
    // 校历上最长的一格。样本那四周里没有它，所以在这里补一个。
    await _pump(
      tester,
      1,
      notes: CalendarNotes({
        DateTime(2026, 9, 10): const ['学位评定委员会会议', '考试周'],
      }),
    );

    expect(_clipped(tester, '学位评定委员会会议 · 考试周'), isFalse);
  });

  testWidgets('只画真的排到课的那几节', (tester) async {
    await _pump(tester, 1);

    // 方案有十四节，这学期最早第 1 节、最晚第 13 节。把十四行全画出来只是多两行
    // 空格。
    expect(find.text('1'), findsOneWidget);
    expect(find.text('13'), findsOneWidget);
    expect(find.text('14'), findsNothing);
  });

  group('当前时刻线', () {
    // 这一学期第一周的周一是 2026-09-07（见 [Timetable.firstMonday]）。
    final monday = DateTime(2026, 9, 7);

    testWidgets('今天那一列画在此刻的位置上', (tester) async {
      await _pump(tester, 1, now: monday.add(const Duration(hours: 14, minutes: 20)));

      expect(find.byKey(const ValueKey('now-line')), findsOneWidget);
    });

    testWidgets('翻到别的周就不画', (tester) async {
      await _pump(tester, 2, now: monday.add(const Duration(hours: 14, minutes: 20)));

      expect(find.byKey(const ValueKey('now-line')), findsNothing);
    });

    testWidgets('第一节之前、最后一节之后都不画', (tester) async {
      await _pump(tester, 1, now: monday.add(const Duration(hours: 7)));
      expect(find.byKey(const ValueKey('now-line')), findsNothing);

      await _pump(tester, 1, now: monday.add(const Duration(hours: 22)));
      expect(find.byKey(const ValueKey('now-line')), findsNothing);
    });
  });

  group('此刻换算成像素', () {
    final rows = _timetable().periodsOf(_timetable().meetings.first)
        .where((p) => p.index >= 1 && p.index <= 13)
        .toList();
    Duration at(int h, int m) => Duration(hours: h, minutes: m);

    test('课上到一半就在那一格的一半', () {
      // 第 7 节 14:00–14:45，在第七行（下标 6）。
      final period = rows.firstWhere((p) => p.index == 7);
      final half = period.from + (period.to - period.from) ~/ 2;

      expect(nowOffset(rows, half, 50), closeTo(6.5 * 50, 1));
    });

    test('课间落在下一节的顶边，不按整天等比挪', () {
      // 第 4 节 11:30 下课、第 5 节 12:00 上课；11:45 时线停在第五行的顶上。
      expect(nowOffset(rows, at(11, 45), 50), 4 * 50);
    });

    test('第一节之前与最后一节之后是 null', () {
      expect(nowOffset(rows, at(7, 0), 50), isNull);
      expect(nowOffset(rows, at(22, 0), 50), isNull);
    });
  });

  group('按天看', () {
    Future<void> pumpDay(WidgetTester tester, int weekday,
        {void Function(int)? onWeekday}) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final timetable = _timetable();
      await tester.pumpWidget(_host(TimetableDayView(
        timetable: timetable,
        tints: const CourseTints.empty().reconcile(
          [for (final course in timetable.courses) course.classCode],
          slotCount: CoursePalette.count,
        ),
        notes: const CalendarNotes.empty(),
        week: 1,
        weekday: weekday,
        onWeekday: onWeekday ?? (_) {},
        onTap: (_) {},
      )));
    }

    testWidgets('选中那天的课一节一块，带起止时刻', (tester) async {
      final timetable = _timetable();
      await pumpDay(tester, 1);

      final monday = timetable.on(week: 1, weekday: 1);
      expect(monday, isNotEmpty);
      for (final meeting in monday) {
        expect(find.text(timetable.courseOf(meeting).courseName), findsWidgets);
      }
      expect(find.text('14:00'), findsOneWidget);
    });

    testWidgets('没课的那天直说', (tester) async {
      await pumpDay(tester, 3);

      expect(find.text('这天没有课'), findsOneWidget);
    });

    testWidgets('点星期条换一天', (tester) async {
      int? picked;
      await pumpDay(tester, 1, onWeekday: (w) => picked = w);
      await tester.tap(find.text('周四'));

      expect(picked, 4);
    });
  });

  testWidgets('「回到本周」出现与否，头部一样高', (tester) async {
    // 先前它跟日期挤在一行，按钮比日期高，翻到别的周时整张表往下跳一截。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final timetable = _timetable();
    // 第 3 周的周一。
    final now = DateTime(2026, 9, 21, 10);

    Future<double> heightAt(int week) async {
      await tester.pumpWidget(_host(TimetableHeader(
        timetable: timetable,
        week: week,
        now: now,
        onWeek: (_) {},
      )));
      return tester.getSize(find.byType(TimetableHeader)).height;
    }

    final atThisWeek = await heightAt(3);
    final elsewhere = await heightAt(5);

    expect(find.text('回到本周'), findsOneWidget);
    expect(elsewhere, atThisWeek);
  });
}
