import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassSnapshotSurface;
import 'package:rucgo/design/page_transitions.dart';

void main() {
  bool frozen(WidgetTester tester) => tester
      .widgetList<SnapshotWidget>(find.byType(SnapshotWidget))
      .any((w) => w.controller.allowSnapshotting);

  bool snapshotSurfaceActive(WidgetTester tester) => tester
      .widgetList<GlassSnapshotSurface>(find.byType(GlassSnapshotSurface))
      .any((w) => w.active);

  testWidgets('二级页转场：推入与退出途中启用快照与坐标系隔离，底页照常让位，停稳后恢复', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      theme: ThemeData(
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android: RucPageTransitionsBuilder(),
            TargetPlatform.iOS: RucPageTransitionsBuilder(),
            TargetPlatform.linux: RucPageTransitionsBuilder(),
          },
        ),
      ),
      home: const Scaffold(body: Center(child: Text('首页'))),
    ));

    expect(frozen(tester), isFalse);
    expect(snapshotSurfaceActive(tester), isFalse);

    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('二级页'))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(frozen(tester), isTrue, reason: '推进来的途中启用快照');
    expect(snapshotSurfaceActive(tester), isTrue, reason: '快照时启用坐标系隔离');

    final snapshot =
        find.ancestor(of: find.text('首页'), matching: find.byType(SnapshotWidget)).first;
    expect(find.descendant(of: snapshot, matching: find.byType(SlideTransition)), findsNothing);
    expect(find.ancestor(of: snapshot, matching: find.byType(SlideTransition)), findsWidgets);

    final x0 = tester.getTopLeft(find.text('首页')).dx;
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(find.text('首页')).dx, lessThan(x0), reason: '底页照常往左让位');

    await tester.pumpAndSettle();
    expect(frozen(tester), isFalse, reason: '盖住以后释放快照');
    expect(snapshotSurfaceActive(tester), isFalse);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(frozen(tester), isTrue, reason: '退出途中启用快照');
    expect(snapshotSurfaceActive(tester), isTrue, reason: '退出快照同样启用坐标系隔离');

    await tester.pumpAndSettle();
    expect(frozen(tester), isFalse, reason: '退回首页后恢复活页');
    expect(snapshotSurfaceActive(tester), isFalse);
  });

  testWidgets('助手展开转场：展开与收回途中启用快照与坐标系隔离，停稳后恢复', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: const Scaffold(body: Center(child: Text('首页'))),
    ));

    nav.currentState!.push(RucRevealRoute<void>(
      origin: const Rect.fromLTWH(300, 700, 56, 56),
      builder: (_) => const Scaffold(body: Text('助手页')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(frozen(tester), isTrue);
    expect(snapshotSurfaceActive(tester), isTrue);

    await tester.pumpAndSettle();
    expect(frozen(tester), isFalse);
    expect(snapshotSurfaceActive(tester), isFalse);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(frozen(tester), isTrue);
    expect(snapshotSurfaceActive(tester), isTrue);

    await tester.pumpAndSettle();
    expect(frozen(tester), isFalse);
    expect(snapshotSurfaceActive(tester), isFalse);
  });
}
