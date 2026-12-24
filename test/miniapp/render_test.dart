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
      tester.view.physicalSize = const Size(390 * 2, 4200 * 2);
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
      expect(find.text('可续借'), findsOneWidget);
      expect(find.text('提交'), findsOneWidget);
      expect(find.text('没认出取件码'), findsOneWidget);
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

  testWidgets('标签栏、面板、确认框、提示：接在页面栈上，用户的操作交回应用', (tester) async {
    await tester.runAsync(_fonts);
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const bundle = r'''
var s = rucgo.state({ tab: 'a', picked: '', answer: '' });
function Picker() {
  return h('Page', { title: '选一本' }, h('Section', null, h('Row', { title: '红楼梦', onPress: function () { rucgo.close('红楼梦'); } })));
}
globalThis.App = function () {
  return h('Tabs', { value: s.tab, onChange: function (v) { s.tab = v; },
      items: [{ value: 'a', label: '检索', icon: 'search' }, { value: 'b', label: '我的', icon: 'person' }] },
    s.tab === 'a'
      ? h('Page', { title: '检索' },
          h('Section', null, h('Row', { title: '选了 ' + s.picked }), h('Row', { title: '答了 ' + s.answer })),
          h('Button', { onPress: function () { rucgo.sheet(Picker).then(function (r) { s.picked = r; rucgo.toast('已选 ' + r, '撤销', function () { s.picked = ''; }); }); } }, '挑一本'),
          h('Button', { onPress: function () { rucgo.dialog({ message: '清掉选的书', confirm: '清掉', cancel: '取消' }).then(function (y) { s.answer = String(y); }); } }, '清掉'))
      : h('Page', { title: '我的' }, h('Section', null, h('Row', { title: '借阅记录' }))));
};
''';
    await tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      home: MiniAppView(
        runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
        bundle: bundle,
        capabilities: (name, args) async => null,
      ),
    ));
    await _settle(tester);
    expect(find.text('检索'), findsWidgets);

    await tester.tap(find.text('挑一本'));
    await _settle(tester);
    expect(find.text('选一本'), findsOneWidget);
    await tester.tap(find.text('红楼梦'));
    await _settle(tester);
    expect(find.text('选一本'), findsNothing);
    expect(find.text('选了 红楼梦'), findsOneWidget);
    expect(find.text('已选 红楼梦'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await _settle(tester);
    expect(find.text('选了 红楼梦'), findsNothing);

    await tester.tap(find.text('清掉').first);
    await _settle(tester);
    expect(find.text('清掉选的书'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await _settle(tester);
    expect(find.text('清掉选的书'), findsNothing);
    expect(find.text('答了 false'), findsOneWidget);

    await tester.tap(find.text('我的').first);
    await _settle(tester);
    expect(find.text('借阅记录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final brightness in Brightness.values) {
    testWidgets('设置页用的几种行：说明、多选、密钥、下一页、清空（${brightness.name}）', (tester) async {
      await tester.runAsync(_fonts);
      tester.view.physicalSize = const Size(390 * 2, 1080 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      const bundle = r'''
var s = rucgo.state({ on: true, kinds: ['a'], key: 'k-123', lead: 30, cleared: 0 });
function Courses() { return h('Page', { title: '不提醒的课程' }); }
globalThis.App = function () {
  return h('Page', { title: '设置' },
    h('Section', { title: '提醒', note: '上课期间不发通知' },
      h('Toggle', { label: '每晚提醒', detail: '列出第二天的课和考试', value: s.on, onChange: function (v) { s.on = v; } }),
      h('Toggle', { label: '周末也提醒', value: false, onChange: function () {} }),
      h('Slider', { label: '提前', unit: '分钟', min: 10, max: 60, step: 10, value: s.lead, onChange: function (v) { s.lead = v; } }),
      h('Link', { label: '不提醒的课程', value: s.kinds.join('+'), onPress: function () { rucgo.open(Courses); } })),
    h('Section', { title: '提醒哪些' },
      h('Choice', { multiple: true, value: s.kinds, onChange: function (v) { s.kinds = v; },
        options: [{ value: 'a', label: '课程' }, { value: 'b', label: '考试' }, { value: 'c', label: '作业' }] })),
    h('Section', { title: '同步' },
      h('Field', { type: 'password', label: '密钥', value: s.key, onChange: function (v) { s.key = v; } }),
      h('Link', { label: '同步到其他设备', detail: '用同一个密钥登录的设备', onPress: function () {} })),
    h('Section', null, h('Button', { danger: true, onPress: function () { s.cleared++; } }, '清空记录' + s.cleared)),
    h('Button', { danger: true }, '页面上的'));
};
''';
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: rucTheme(brightness),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MiniAppView(
            runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
            bundle: bundle,
            capabilities: (name, args) async => null,
          ),
        ),
      ));
      await _settle(tester);
      expect(find.text('列出第二天的课和考试'), findsOneWidget);
      expect(find.text('上课期间不发通知'), findsOneWidget);
      expect(find.text('30 分钟'), findsOneWidget);

      // 多选交回去的照选项的先后排，再点一下去掉。
      await tester.tap(find.text('作业'));
      await _settle(tester);
      await tester.tap(find.text('考试'));
      await _settle(tester);
      expect(find.text('a+b+c'), findsOneWidget);
      await tester.tap(find.text('课程'));
      await _settle(tester);
      expect(find.text('b+c'), findsOneWidget);
      await _shot(tester, 'settings-rows-${brightness.name}');

      EditableText field() => tester.widget(find.byType(EditableText));
      expect(field().obscureText, isTrue);
      await tester.tap(find.byTooltip('显示'));
      await _settle(tester);
      expect(field().obscureText, isFalse);

      await tester.tap(find.text('清空记录0'));
      await _settle(tester);
      expect(find.text('清空记录1'), findsOneWidget);
      await tester.tap(find.text('不提醒的课程'));
      await _settle(tester);
      await _settle(tester);
      expect(find.text('不提醒的课程'), findsWidgets);
      expect(find.text('每晚提醒'), findsNothing);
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
