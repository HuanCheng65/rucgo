// 排版回归：第四轮评测截图里出过问题的写法（Stat 的 label、卡片里的边距、横排里套竖排、
// Ring 居中、图表横轴的字）。MINIAPP_SHOTS=目录 出截图。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/app_view.dart';

import 'example_apps.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
  }

  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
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
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('排版（${brightness.name}）', (tester) async {
      await tester.runAsync(_fonts);
      tester.view.physicalSize = const Size(390 * 2, 1500 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: rucTheme(brightness),
          home: MiniAppView(
            title: layoutApp.name,
            runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
            bundle: File(layoutApp.bundlePath!).readAsStringSync(),
            capabilities: (name, args) async => null,
            onLog: (level, message) => debugPrint('[$level] $message'),
          ),
        ),
      ));
      await _settle(tester);
      // Stat 的 label 要画出来。
      expect(find.text('东区食堂'), findsOneWidget);
      expect(find.text('当前绩点'), findsOneWidget);
      expect(find.text('一共花了'), findsOneWidget);
      // 卡片里的段落与行的标题左对齐。
      final para = tester.getTopLeft(find.textContaining('上周在食堂花得最多'));
      final row = tester.getTopLeft(find.text('餐饮'));
      expect(para.dx, row.dx);
      // 卡片里的 Stat 与行左对齐；页面上的 Stat 与卡片的分组标题外沿对齐（页边距）。
      expect(tester.getTopLeft(find.text('一共花了')).dx, row.dx);
      await _shot(tester, 'layout-${brightness.name}');

      await tester.tap(find.text('打开统计'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('开始专注'), findsOneWidget);
      // 居中的 Stack 里，环也居中。
      final ring = tester.getCenter(find.text('25:00'));
      expect(ring.dx, closeTo(195, 1));
      await _shot(tester, 'layout-${brightness.name}-stats');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
