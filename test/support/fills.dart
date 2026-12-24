/// 往每一种列表项的每个位置都放东西，拿真实页面看放得下、放得对。给了 ITEM_SHOTS（一个文件夹）就存图。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';

final _shots = Platform.environment['ITEM_SHOTS'];
final _boundary = GlobalKey();

/// 放在 MaterialApp.builder 上；没装应用时原样。
Widget fillsHost(BuildContext context, Widget? child) => switch (_kernel) {
  final kernel? => RepaintBoundary(key: _boundary, child: PluginHost(kernel: kernel, child: child!)),
  null => child!,
};

Kernel? _kernel;

/// 装一个应用：标题后面一个标签「后」，说明下面一行字「下面一行」，右上角一个图标。给了 [source] 就用它。
Future<void> installFills(WidgetTester tester, {String? source}) async {
  final kernel = _kernel = Kernel();
  final host = JsHost();
  addTearDown(() {
    _kernel = null;
    host.dispose();
  });
  const parts = {
    ItemPlace.afterTitle: "h('Badge', { text: '后', tone: 'warning' })",
    ItemPlace.belowInfo: "h('Text', { text: '下面一行' })",
    ItemPlace.topRight: "h('Icon', { name: 'star' })",
  };
  String fill(ItemPoint<Object?> p) =>
      "wrap('${p.name}', (_, Original) => h(Original, null, "
      "${p.places.map((x) => "h('${x.node}', null, ${parts[x]})").join(', ')}));";

  await tester.runAsync(() async {
    if (_shots != null) {
      Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
      for (final (family, path) in [
        ('Roboto', Platform.environment['MAIL_SHOTS_FONT']!),
        ('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
        ('Manrope', 'assets/fonts/Manrope.ttf'),
      ]) {
        await (FontLoader(family)..addFont(file(path))).load();
      }
    }
    await kernel.install(JsPlugin(
      id: 'fills',
      source: source ?? openWrapPoints.whereType<ItemPoint<Object?>>().map(fill).join('\n'),
      codecs: const {},
      host: host,
      wraps: miniAppWrapPoints,
      sliceLimit: const Duration(milliseconds: 200),
    ));
  });
}

/// 装一个把整页 [point] 换成 [page] 的。
Future<void> installPage<D>(WidgetTester tester, PagePoint<D> point, Widget Function(D data) page) async {
  final kernel = _kernel = Kernel();
  addTearDown(() => _kernel = null);
  await tester.runAsync(() => kernel.install(_Page<D>(point, page)));
}

class _Page<D> extends Plugin {
  _Page(this.point, this.page);

  final PagePoint<D> point;
  final Widget Function(D data) page;

  @override
  String get id => 'page';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.wrap(point.name, (BuildContext _, D data, Widget _) => page(data));
}

Future<void> shotFills(WidgetTester tester, String name) async {
  if (_shots != null) {
    final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await box.toImage(pixelRatio: 1.5);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
    });
  }
}

/// [n] 条都放上了，字没有被裁掉（在自己那一条的范围里），没有溢出。
Future<void> expectFills(WidgetTester tester, String name, {int? n}) async {
  await shotFills(tester, name);
  expect(tester.takeException(), isNull);
  for (final text in ['后', '下面一行']) {
    final found = find.text(text);
    expect(found, n == null ? findsWidgets : findsNWidgets(n), reason: text);
    for (final e in found.evaluate()) {
      final item = find.ancestor(
        of: find.byElementPredicate((x) => x == e),
        matching: find.byWidgetPredicate((w) => w is PluginWrap && w.point is ItemPoint),
      );
      final outer = tester.getRect(item.first), inner = tester.getRect(find.byElementPredicate((x) => x == e));
      expect(outer.inflate(0.5).contains(inner.topLeft) && outer.inflate(0.5).contains(inner.bottomRight), isTrue,
          reason: '$name 的「$text」$inner 超出了那一条 $outer');
    }
  }
}
