// 迷你应用自己写的动画与手势（miniapps/sdk/motion.ts）。
// MINIAPP_SHOTS=目录 时把几段过程逐帧存成图。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/motion.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/app_view.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/miniapp/gestures.dart';
import 'package:rucgo/miniapp/motion_values.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];
final _runtime = File('assets/miniapp/runtime.js').readAsStringSync();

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

/// 等后台那份跑完这一步（时间不走）。
Future<void> _js(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump();
  }
}

/// 连着画 [frames] 帧，每帧存一张。
Future<void> _film(WidgetTester tester, String name, int frames, {int every = 2}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (_shots == null || i % every != 0) continue;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$name-${'$i'.padLeft(3, '0')}.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }
}

late MiniAppHost _host;
final _logs = <String>[];

Future<void> _open(WidgetTester tester, String bundle, {bool reduced = false}) async {
  final store = <String, Object?>{};
  _logs.clear();
  tester.view.physicalSize = const Size(390, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _host = (await tester.runAsync(() async {
    await _fonts();
    return MiniAppHost.start(
      runtime: _runtime,
      bundle: bundle,
      capabilities: (name, args) async {
        if (args is! Map) return null;
        if (name.startsWith('store.set')) store['${args['key']}'] = args['value'];
        return name.startsWith('store.get') ? store['${args['key']}'] : null;
      },
      onLog: (l, m) => _logs.add('$l $m'),
    );
  }))!;
  await tester.pumpWidget(
    MaterialApp(
      theme: rucTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(size: const Size(390, 760), disableAnimations: reduced),
        child: RepaintBoundary(key: const ValueKey('shot'), child: MiniAppView.hosted(host: _host, title: '')),
      ),
    ),
  );
  await _js(tester);
  expect(_host.error, isNull);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  _host.dispose();
}

/// 只用运行时，不带 SDK：`$m` 这些照 SDK 产出的样子写。
String _app(String body, {String top = ''}) =>
    'var h = globalThis.h; $top; globalThis.App = function () { $body };';

Offset _at(WidgetTester tester, String text) => tester.getCenter(find.text(text));

void main() {
  testWidgets('普通的数变了就动过去，不跳；from 是第一次出现时从哪来', (tester) async {
    await _open(
      tester,
      _app(
        'return h("Page", { title: "" }, h("Text", { text: "按" }),'
        'h("Motion", { x: s.on ? 100 : 0, from: { opacity: 0, y: 50 } }, h("Text", { text: "块" })),'
        'h("Button", { label: "开", onPress: function () { s.on = !s.on; } }));',
        top: 'var s = rucgo.state({ on: false })',
      ),
    );
    final opacity = find.ancestor(of: find.text('块'), matching: find.byType(Opacity)).first;
    final y0 = _at(tester, '块').dy;
    expect(tester.widget<Opacity>(opacity).opacity, lessThan(0.5));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<Opacity>(opacity).opacity, 1);
    expect(_at(tester, '块').dy, closeTo(y0 - 50, 2));

    final x0 = _at(tester, '块').dx;
    await tester.tap(find.text('开'));
    await _js(tester);
    final seen = <double>[];
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      seen.add(_at(tester, '块').dx - x0);
    }
    expect(seen.any((x) => x > 5 && x < 60), isTrue, reason: '$seen');
    expect(seen.last, closeTo(100, 0.5));
    // 到了就不再要帧。
    expect(tester.binding.hasScheduledFrame, isFalse);
    await _close(tester);
  });

  testWidgets('拖动：当帧跟手，不等应用；松手停到最近一处，应用收到会停在哪', (tester) async {
    await _open(
      tester,
      _app(
        r'return h("Page", { title: "" }, h("Gesture", { drag: { x: X, minX: -200, maxX: 200, snapX: [-200, 0, 200], onEnd: function (e) { s.to = e.toX; } } },'
        r'h("Motion", { x: X, opacity: { $x: X, in: [0, 200], out: [1, 0.5] } }, h("Text", { text: "卡" }))), h("Text", { text: "停在" + s.to }));',
        top: r'var s = rucgo.state({ to: "" }); var X = { $m: "x", v: 0 }',
      ),
    );
    final x0 = _at(tester, '卡').dx;
    final g = await tester.startGesture(_at(tester, '卡'));
    await g.moveBy(const Offset(20, 0));
    await g.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(_at(tester, '卡').dx - x0, closeTo(80, 0.5));
    expect(tester.widget<Opacity>(find.ancestor(of: find.text('卡'), matching: find.byType(Opacity)).first).opacity, closeTo(0.8, 0.01));
    await g.moveBy(const Offset(60, 0));
    await g.up();
    await _js(tester);
    expect(find.text('停在200'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 1));
    expect(_at(tester, '卡').dx - x0, closeTo(200, 0.5));
    await _close(tester);
  });

  testWidgets('x.to 走完交回 true，被接管交回 false；一串数依次经过', (tester) async {
    await _open(
      tester,
      _app(
        r'return h("Page", { title: "" }, h("Motion", { x: X }, h("Text", { text: "块" })), h("Text", { text: s.log }),'
        r'h("Button", { label: "动", onPress: function () { go({ to: [50, 100], duration: 200, curve: "linear" }, "一"); } }),'
        r'h("Button", { label: "改", onPress: function () { go({ to: 0, duration: 200 }, "二"); } }));',
        top: r'var s = rucgo.state({ log: "" }); var X = { $m: "x", v: 0 };'
            r'function go(o, n) { rucgo.call("ui.motion", Object.assign({ id: "x", v: 0 }, o)).then(function (ok) { s.log += n + ok; }); }',
      ),
    );
    final x0 = _at(tester, '块').dx;
    await tester.tap(find.text('动'));
    await _js(tester);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_at(tester, '块').dx - x0, closeTo(50, 1));
    await tester.tap(find.text('改'));
    await _js(tester);
    await tester.pump(const Duration(milliseconds: 250));
    await _js(tester);
    expect(find.text('一false二true'), findsOneWidget);
    expect(_at(tester, '块').dx - x0, 0);
    await _close(tester);
  });

  testWidgets('每帧函数：跟着时间走；碰不到外面，写成死循环就停在最后一次，别的照走', (tester) async {
    await _open(
      tester,
      _app(
        r'return h("Page", { title: "" }, T({ $f: "({ t }) => Math.floor(t * 10) + \" 格\"", a: { t: { $clock: 0 } }, v: "" }),'
        r'T({ $f: "({ t }) => { if (t > 0.5) while (true) {} return \"慢\" + (t > 0.2) }", a: { t: { $clock: 0 } }, v: "" }),'
        r'T({ $f: "() => typeof rucgo + typeof fetch + typeof h", a: {}, v: "" }));',
        top: 'function T(x) { return h("Text", { text: x }); }',
      ),
    );
    expect(find.text('undefinedundefinedundefined'), findsOneWidget);
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.textContaining(RegExp(r'^1[01] 格$')), findsOneWidget);
    expect(find.text('慢true'), findsOneWidget);
    expect(_logs.where((l) => l.contains('算得太久')), hasLength(1));
    await _close(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('页面滚动写进会动的数，和滚动在同一帧', (tester) async {
    await _open(
      tester,
      _app(
        r'var rows = []; for (var i = 0; i < 40; i++) rows.push(h("Row", { title: "行" + i }));'
        r'return h("Page", { title: "", scroll: Y }, h("Text", { text: Y }), h("Section", {}, rows));',
        top: r'var Y = { $m: "y", v: 0 }',
      ),
    );
    await tester.pumpAndSettle();
    await tester.fling(find.byType(Scrollable).first, const Offset(0, -60), 600);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final pixels = tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      expect(find.text('${pixels.round()}'), findsOneWidget);
    }
    await tester.pumpAndSettle();
    await _close(tester);
  });

  testWidgets('左滑的行一直跟手，划过一大半松手做第一个按钮的事', (tester) async {
    final fired = <int>[];
    await tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 400,
          child: MiniSwipeRow(
            actions: const [MiniSwipeAction(label: '删除', handler: 1), MiniSwipeAction(label: '改', handler: 2)],
            onAction: fired.add,
            child: const SizedBox(height: 56, child: Text('行')),
          ),
        ),
      ),
    ));
    final x0 = _at(tester, '行').dx;
    final finger = await tester.startGesture(const Offset(390, 20));
    await finger.moveBy(const Offset(-30, 0));
    await tester.pump();
    final x1 = _at(tester, '行').dx;
    // 过了两个按钮的宽度也不变沉。
    for (var i = 0; i < 5; i++) {
      await finger.moveBy(const Offset(-50, 0));
    }
    await tester.pump();
    expect(_at(tester, '行').dx - x1, moreOrLessEquals(-250, epsilon: .1));
    expect(x1, lessThanOrEqualTo(x0));
    await finger.up();
    expect(fired, [1]);
    await tester.pumpAndSettle();
    // 应用没把行拿掉：收回原处。
    expect(_at(tester, '行').dx, moreOrLessEquals(x0, epsilon: 1));
  });

  for (final reduced in [false, true]) {
    testWidgets('图表换数据：${reduced ? '减少动态效果时直接到位' : '半路又变，从此刻接着走'}', (tester) async {
      await _open(
        tester,
        _app(
          'return h("Page", { title: "" }, h("Chart", { data: [{ label: "一", value: s.v }, { label: "二", value: 100 }] }),'
          'h("Button", { label: "加", onPress: function () { s.v += 40; } }));',
          top: 'var s = rucgo.state({ v: 0 })',
        ),
        reduced: reduced,
      );
      await tester.pumpAndSettle();
      double shown() {
        final p = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .firstWhere((p) => '${p.runtimeType}' == '_ChartPainter') as dynamic;
        final t = Motion.enterCurve.transform((p.turn as Animation<double>).value);
        final from = (p.from as List<List<double?>>)[0][0]!;
        final to = (p.to[0].values as List<double?>)[0]!;
        return from + (to - from) * t;
      }

      expect(shown(), 0);
      await tester.tap(find.text('加'));
      await _js(tester);
      if (reduced) {
        expect(shown(), 40);
        await _close(tester);
        return;
      }
      await tester.pump(const Duration(milliseconds: 60));
      final mid = shown();
      expect(mid, inExclusiveRange(0, 40));
      await tester.tap(find.text('加'));
      await _js(tester);
      expect(shown(), inInclusiveRange(mid - .01, 80));
      await tester.pumpAndSettle();
      expect(shown(), 80);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await _close(tester);
    });
  }

  testWidgets('减少动态效果：直接到位，时间不走', (tester) async {
    await _open(
      tester,
      _app(
        r'return h("Page", { title: "" }, h("Motion", { x: s.on ? 100 : 0, from: { opacity: 0 } }, h("Text", { text: "块" })),'
        r'h("Text", { text: { $f: "({ t }) => \"钟\" + t", a: { t: { $clock: 0 } }, v: "" } }),'
        'h("Button", { label: "开", onPress: function () { s.on = !s.on; } }));',
        top: 'var s = rucgo.state({ on: false })',
      ),
      reduced: true,
    );
    final x0 = _at(tester, '块').dx;
    await tester.tap(find.text('开'));
    await _js(tester);
    expect(_at(tester, '块').dx - x0, 100);
    expect(find.text('钟0'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('单词卡：翻面、划走、下一张顶上来', (tester) async {
    await _open(tester, File('test/fixtures/miniapps/flashcards.js').readAsStringSync());
    await _film(tester, 'cards-1in', 40);
    expect(find.text('resilient'), findsOneWidget);
    await tester.tap(find.text('resilient'));
    await _js(tester);
    await _film(tester, 'cards-2flip', 60);
    final meaning = find.text('有韧性的，能很快恢复的');
    expect(meaning.hitTestable(), findsOneWidget);
    final g = await tester.startGesture(tester.getCenter(meaning));
    for (var i = 0; i < 16; i++) {
      await g.moveBy(const Offset(10, 1));
      await _film(tester, 'cards-3drag${'$i'.padLeft(2, '0')}', 1);
    }
    await g.up();
    await _js(tester);
    await _film(tester, 'cards-4out', 14);
    await _js(tester);
    await _film(tester, 'cards-5next', 50);
    expect(meaning, findsNothing);
    expect(find.text('ambiguous').hitTestable(), findsOneWidget);
    expect(_logs, isEmpty);
    await _close(tester);
  });

  test('每帧函数的开销', () {
    const src = '({ t, i }) => 160 + Math.sin(t * 2 + i) * 60';
    final frames = MiniFrames();
    final batch = [for (var i = 0; i < 200; i++) (src, <String, Object?>{'t': 1.5, 'i': i})];
    frames.run(batch, null);
    final sw = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      frames.run(batch, null);
    }
    // ignore: avoid_print
    print('200 个每帧函数一帧 ${sw.elapsedMicroseconds / 100} µs');
    expect(frames.run(batch, null).first, closeTo(160 + 60 * 0.1411, 0.1));
  });
}
