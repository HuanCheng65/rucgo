// 迷你应用技术验证：JS 交出的界面树能不能画出来、点了能不能更新，顺带在本机量一下
// JS 与解析的耗时（只作相对参考，真机数字看调试页的「自动测量」）。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp_spike/renderer.dart';
import 'package:rucgo/miniapp_spike/runtime.dart';
import 'package:rucgo/miniapp_spike/spike_page.dart';

final _shots = Platform.environment['SPIKE_SHOTS'];

Future<void> _fonts() async {
  final cjk = File('/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  if (!cjk.existsSync()) return;
  final bytes = ByteData.sublistView(cjk.readAsBytesSync());
  for (final family in ['Roboto', 'Manrope']) {
    await (FontLoader(family)..addFont(Future.value(bytes))).load();
  }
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

/// 让排队的 JS 调用跑完：真实地等一会儿，再推几帧。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  test('三个应用在 QuickJS 里的耗时（本机）', () async {
    final sdk = File('assets/miniapp_spike/sdk.js').readAsStringSync();
    final apps = File('assets/miniapp_spike/apps.js').readAsStringSync();
    for (final background in [false, true]) {
      final rt = await MiniRuntime.start(sdk, apps, background: background);
      final lines = ['${background ? '后台' : '界面线程'}：启动 ${(rt.startUs / 1000).toStringAsFixed(1)} ms'];
      for (final app in ['counter', 'parcels', 'search']) {
        var r = await rt.mount(app);
        var map = jsonDecode(r.json) as Map<String, Object?>;
        final count = [0];
        MiniNode.parse(map['tree'], count);
        final js = <int>[], rtt = <int>[], dec = <int>[];
        for (var i = 0; i < 60; i++) {
          final tree = MiniNode.parse(map['tree'], [0]);
          final (target, value) = switch (app) {
            'counter' => (tree.find((n) => n.str('label') == '加')!, null),
            'parcels' => (tree.find((n) => n.type == 'List')!.children[(i * 7) % 50], null),
            _ => (tree.find((n) => n.type == 'Search')!, '数据结构'.substring(0, i % 4 + 1)),
          };
          r = await rt.dispatch(map['v']! as int, target.handler(app == 'search' ? 'onChange' : 'onTap')!, value);
          expect(r.json, isNotEmpty);
          final sw = Stopwatch()..start();
          map = jsonDecode(r.json) as Map<String, Object?>;
          MiniNode.parse(map['tree'], [0]);
          dec.add(sw.elapsedMicroseconds);
          js.add(r.jsUs);
          rtt.add(r.roundTripUs);
        }
        String med(List<int> x) => ((x..sort())[x.length ~/ 2] / 1000).toStringAsFixed(2);
        lines.add('  $app 节点 ${count[0]}  文本 ${(r.json.length / 1024).toStringAsFixed(0)} KB  '
            'JS ${med(js)}  往返 ${med(rtt)}  解析 ${med(dec)} ms');
      }
      rt.dispose();
      // ignore: avoid_print
      print(lines.join('\n'));
    }
  });

  testWidgets('画出来、点了会更新', (tester) async {
    await tester.runAsync(_fonts);
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      home: const RepaintBoundary(key: ValueKey('shot'), child: MiniAppSpikePage()),
    ));
    await _settle(tester);
    expect(find.text('今天喝水'), findsOneWidget);
    await _shot(tester, '1-counter');

    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('加'));
      await _settle(tester);
    }
    expect(find.text('3'), findsOneWidget);
    await tester.tap(find.text('记录'));
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('共加了 3 次'), findsOneWidget);
    await _shot(tester, '2-counter-tapped');

    await tester.tap(find.text('取快递'));
    await _settle(tester);
    expect(find.textContaining('件待取'), findsOneWidget);
    final before = tester.widget<Text>(find.textContaining('件待取')).data!;
    await _shot(tester, '3-parcels');
    await tester.tap(find.byType(InkWell).at(4));
    await _settle(tester);
    final after = tester.widget<Text>(find.textContaining('件待取')).data!;
    expect(after, isNot(before));

    await tester.tap(find.text('搜课'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '数据');
    await _settle(tester);
    expect(find.textContaining('门'), findsWidgets);
    await _shot(tester, '4-search');

    // 后台线程：同样能点。
    await tester.tap(find.text('后台线程'));
    await _settle(tester);
    await tester.tap(find.text('计数'));
    await _settle(tester);
    await tester.tap(find.text('加'));
    await _settle(tester);
    expect(find.text('1'), findsOneWidget);
    await _shot(tester, '5-background');
    await tester.pumpWidget(const SizedBox());
  });
}
