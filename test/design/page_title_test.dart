import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/theme.dart';

void main() {
  testWidgets('滚下去以后内容变短：回到顶端，大标题也回来', (tester) async {
    final rows = ValueNotifier(40);
    addTearDown(rows.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: rows,
            builder: (context, n, _) => RucPage(
              title: '应用的改动',
              children: [for (var i = 0; i < n; i++) SizedBox(height: 60, child: Text('第 $i 行'))],
            ),
          ),
        ),
      ),
    );
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
    await tester.pumpAndSettle();
    rows.value = 1;
    await tester.pumpAndSettle();

    double shown(Finder title) => tester
        .widgetList<Opacity>(find.ancestor(of: title, matching: find.byType(Opacity)))
        .fold(1, (all, o) => all * o.opacity);
    // 只剩大标题那一个，而且看得见。
    expect(find.text('应用的改动'), findsOneWidget);
    expect(shown(find.text('应用的改动')), 1);
    expect(tester.getTopLeft(find.text('应用的改动')).dy, greaterThan(barHeight / 2));
  });
}
