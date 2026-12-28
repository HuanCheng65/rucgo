import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/motion_kit.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';

void main() {
  Future<void> show(WidgetTester tester, {required bool bar, required VoidCallback onPressed}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = tester.view.viewPadding = const FakeViewPadding(bottom: 24 * 3);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: RucPage(
          title: '访客预约',
          bottomBar: bar ? RucButton(label: '预约访客', onPressed: onPressed) : null,
          children: const [SizedBox(height: 100)],
        ),
      ),
    ));
    ScaffoldMessenger.of(tester.element(find.byType(RucPage))).showRucSnackBar('已存为草稿');
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
  }

  testWidgets('提示条停在底部主按钮上方，按钮照样能按', (tester) async {
    var pressed = 0;
    await show(tester, bar: true, onPressed: () => pressed++);
    expect(tester.getBottomLeft(find.text('已存为草稿')).dy, lessThan(tester.getTopLeft(find.byType(RucButton)).dy));
    await tester.tap(find.text('预约访客'));
    expect(pressed, 1);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(find.text('已存为草稿'), findsNothing);
  });

  testWidgets('没有主按钮的页面，提示条仍在屏幕底部', (tester) async {
    await show(tester, bar: false, onPressed: () {});
    expect(tester.getBottomLeft(find.text('已存为草稿')).dy, greaterThan(844 - 24 - 40));
  });
}
