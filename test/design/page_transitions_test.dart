import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/page_transitions.dart';

void main() {
  final nav = GlobalKey<NavigatorState>();

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        navigatorKey: nav,
        theme: ThemeData(
          pageTransitionsTheme: const PageTransitionsTheme(builders: {
            TargetPlatform.android: RucPageTransitionsBuilder(),
          }),
        ),
        home: const Text('首页'),
      ));

  /// 首页那一层的快照开关。
  bool frozen(WidgetTester tester) => tester
      .widget<SnapshotWidget>(find.ancestor(of: find.text('首页', skipOffstage: false), matching: find.byType(SnapshotWidget, skipOffstage: false)).first)
      .controller
      .allowSnapshotting;

  testWidgets('上面一页推进来、退出去时，被盖住的那页拍成图拿着动，停下后换回真页面', (tester) async {
    await pump(tester);
    expect(frozen(tester), isFalse);

    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Text('二级页')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(frozen(tester), isTrue, reason: '推进来的途中');
    // 快照只能包页面本身：位移包进快照里，底下那页就定在原地不让位了。
    final snapshot = find.ancestor(of: find.text('首页'), matching: find.byType(SnapshotWidget)).first;
    expect(find.descendant(of: snapshot, matching: find.byType(SlideTransition)), findsNothing);
    expect(find.ancestor(of: snapshot, matching: find.byType(SlideTransition)), findsWidgets);
    final x0 = tester.getTopLeft(find.text('首页')).dx;
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(find.text('首页')).dx, lessThan(x0), reason: '底下那页照常往左让');
    await tester.pumpAndSettle();
    expect(frozen(tester), isFalse, reason: '盖住以后不在屏幕上，用不着快照');

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(frozen(tester), isTrue, reason: '退出去的途中');
    await tester.pumpAndSettle();
    expect(frozen(tester), isFalse, reason: '回到首页，照常画，动画照常动');
  });
}
