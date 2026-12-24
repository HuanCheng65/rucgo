import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassButton;
import 'package:rucgo/design/floating.dart';
import 'package:rucgo/design/menu.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/theme.dart';

/// 包了一层的菜单按钮，如应用的「⋯」。
class _More extends StatelessWidget implements RucBarItem {
  const _More();

  @override
  Widget build(BuildContext context) => RucMenu(
    semanticLabel: '更多',
    groups: [
      [RucMenuItem(icon: Icons.tune, label: '管理', onTap: () {})],
    ],
    triggerBuilder: (context, toggle) => RucBarAction(icon: Icons.more_horiz, tooltip: '更多', onPressed: toggle),
  );
}

final _add = RucBarAction(icon: Icons.add, tooltip: '添加', onPressed: () {});

/// 给 `BAR_SHOTS=目录` 时把画面存进去，按住、拖动、滚动的过程逐帧看。
final _shots = Platform.environment['BAR_SHOTS'];

void main() {
  Future<void> open(WidgetTester tester, List<Widget> actions) async {
    tester.view.physicalSize = const Size(1080, 1200);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 90);
    addTearDown(tester.view.reset);
    if (_shots != null) {
      final font = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())))).load();
    }
    await tester.pumpWidget(
      RepaintBoundary(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: rucTheme(Brightness.light),
          home: Scaffold(
            body: RucPage(
              title: '宿舍电量',
              actions: actions,
              children: [for (var i = 0; i < 40; i++) SizedBox(height: 60, child: Text('第 $i 行'))],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_shots == null) return;
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
      if (boundary.debugNeedsPaint) return;
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  testWidgets('包了一层的按钮也合进同一枚玻璃，只有一个时仍是圆钮', (tester) async {
    await open(tester, [_add, const _More()]);
    final group = find.byType(RucGlassGroup);
    expect(group, findsOneWidget);
    for (final icon in [Icons.add, Icons.more_horiz]) {
      expect(find.descendant(of: group, matching: find.byIcon(icon)), findsOneWidget);
    }
    expect(find.byType(GlassButton), findsNothing);
    await shot(tester, 'group');
    await tester.tap(find.byIcon(Icons.more_horiz));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      await shot(tester, 'menu${'$i'.padLeft(2, '0')}');
    }
    await tester.pumpAndSettle();
    expect(find.text('管理'), findsOneWidget);

    await open(tester, [const _More()]);
    expect(group, findsNothing);
    expect(find.byType(GlassButton), findsOneWidget);
  });

  testWidgets('顶栏不裁玻璃的阴影和按住时撑大的那一圈，滑走时只裁上边', (tester) async {
    await open(tester, [_add]);
    ClipRect bar() => tester.widget(find.ancestor(of: find.byIcon(Icons.add), matching: find.byType(ClipRect)).last);
    expect(bar().clipBehavior, Clip.none);

    final press = await tester.startGesture(tester.getCenter(find.byIcon(Icons.add)));
    for (var i = 0; i < 16; i++) {
      if (i > 4 && i < 12) await press.moveBy(const Offset(-2, 12));
      await tester.pump(const Duration(milliseconds: 32));
      await shot(tester, 'press${'$i'.padLeft(2, '0')}');
    }
    expect(bar().clipBehavior, Clip.none);
    await press.up();
    await tester.pumpAndSettle();

    final drag = await tester.startGesture(const Offset(180, 300));
    var hid = false;
    for (var i = 0; i < 30; i++) {
      await drag.moveBy(const Offset(0, -6));
      await tester.pump(const Duration(milliseconds: 16));
      await shot(tester, 'scroll${'$i'.padLeft(2, '0')}');
      if (bar().clipBehavior == Clip.none) continue;
      hid = true;
      final rect = bar().clipper!.getClip(const Size(360, barHeight));
      expect(rect.top, inInclusiveRange(-16, 0));
      expect(rect.bottom, greaterThan(barHeight + 100));
    }
    expect(hid, isTrue);
    await drag.up();
    await tester.pumpAndSettle();
  });
}
