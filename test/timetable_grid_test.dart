import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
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
Future<void> _pump(WidgetTester tester, int week) async {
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
      week: week,
      onTap: (_) {},
    ),
  ));
}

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

  testWidgets('只画真的排到课的那几节', (tester) async {
    await _pump(tester, 1);

    // 方案有十四节，这学期最早第 1 节、最晚第 13 节。把十四行全画出来只是多两行
    // 空格。
    expect(find.text('1'), findsOneWidget);
    expect(find.text('13'), findsOneWidget);
    expect(find.text('14'), findsNothing);
  });
}
