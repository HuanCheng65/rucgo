import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/app_view.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
  }

  const cjk = '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc';
  await load('Roboto', cjk);
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  final sdk = Platform.environment['FLUTTER_ROOT'];
  if (sdk != null) await load('MaterialIcons', '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('组件目录（${brightness.name}）', (tester) async {
      await tester.runAsync(_fonts);
      tester.view.physicalSize = const Size(390 * 2, 3000 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: rucTheme(brightness),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MiniAppView(
            runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
            bundle: File('assets/miniapp/demo/catalog.js').readAsStringSync(),
            capabilities: (name, args) async => null,
            onAskRemi: (_, _) {},
          ),
        ),
      ));
      await _settle(tester);
      expect(find.text('东门菜鸟驿站'), findsWidgets);
      expect(find.textContaining('不认识'), findsNothing);
      await _shot(tester, 'catalog-${brightness.name}');

      // 点了会回到 JS 再画回来。
      await tester.tap(find.text('已取').last);
      await _settle(tester);
      expect(find.text('撤销'), findsOneWidget);
      await tester.tap(find.text('全部').first);
      await _settle(tester);
      await tester.tap(find.text('第 5 章'));
      await _settle(tester);
      await tester.tap(find.text('上课时不提醒'));
      await _settle(tester);
      await _shot(tester, 'catalog-${brightness.name}-tapped');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('应用出错：显示报错，可以复制，给了 onFix 有「修复」', (tester) async {
    await tester.runAsync(_fonts);
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    String? fixed;
    await tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      home: RepaintBoundary(
        key: const ValueKey('shot'),
        child: MiniAppView(
          title: '取件码',
          runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
          bundle: 'globalThis.App = function () { const list = undefined; return list.filter(Boolean); };',
          capabilities: (name, args) async => null,
          onFix: (error) => fixed = error,
        ),
      ),
    ));
    await _settle(tester);
    expect(find.text('这个应用出错了'), findsOneWidget);
    expect(find.text('复制错误信息'), findsOneWidget);
    await _shot(tester, 'app-error');
    await tester.tap(find.text('修复'));
    expect(fixed, contains('filter'));
    await tester.pumpWidget(const SizedBox());
  });
}
