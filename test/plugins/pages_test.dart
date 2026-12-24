// 应用接管 App 的整页：餐费预算（miniapps/examples/cardhome）换掉校园卡页，再停用恢复。
// PLUGIN_SHOTS=目录 出截图。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/capabilities.dart';

import '../miniapp/example_apps.dart';

final _shots = Platform.environment['PLUGIN_SHOTS'];

Capability _read(String name, String scope, Object? Function(String caller, Map<String, Object?> a) run) => Capability(
  name: name,
  version: 1,
  consequence: Consequence.read,
  scope: scope,
  description: '',
  run: (c, a) async => run(c.id, a),
);

/// 原来的校园卡页：数一数建过几次，看状态留没留住。
class _Native extends StatefulWidget {
  const _Native();

  static var built = 0;

  @override
  State<_Native> createState() => _NativeState();
}

class _NativeState extends State<_Native> {
  var _taps = 0;

  @override
  void initState() {
    super.initState();
    _Native.built++;
  }

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: Center(child: TextButton(onPressed: () => setState(() => _taps++), child: Text('原来的页 $_taps'))));
}

void main() {
  late Kernel kernel;
  late JsHost host;
  late Map<String, Object?> store;
  late CapabilityRegistry registry;

  setUp(allowExamples);
  setUp(() {
    // 上一个测试里读到一半的资源，它的 Future 在这个测试里等不到。
    rootBundle.clear();
    kernel = Kernel();
    host = JsHost();
    store = {};
    _Native.built = 0;
    registry = CapabilityRegistry([
      _read('store.get', 'store', (_, a) => store[a['key']]),
      _read('store.set', 'store', (caller, a) {
        store = {...store, a['key']! as String: a['value']};
        CallerStores.changes.add((caller, store));
        return null;
      }),
      _read('card.account.get', 'card:read', (_, _) => {'balance': 23450, 'status': '正常'}),
      _read('card.trades.list', 'card:read', (_, _) => [
        {'at': '2026-12-21T12:00:00', 'merchant': '东区食堂', 'kind': '消费', 'amount': -1850},
        {'at': '2026-12-20T18:00:00', 'merchant': '集天餐厅', 'kind': '消费', 'amount': -2400},
      ]),
    ]);
  });

  tearDown(() {
    MiniAppHosts.stopAll();
    host.dispose();
  });

  MiniAppPlugin plugin({MiniAppManifest app = cardHomeApp}) => MiniAppPlugin(
    app: app,
    manifest: const {
      'wraps': ['page.card@1'],
    },
    code: () => loadMiniAppCode(app),
    snapshot: () async => store,
    host: host,
    points: miniAppWrapPoints,
    codecs: const {},
    send: (_) async {},
    open: (app, context) => MiniAppHosts.open(app, registry, context),
  );

  /// 让应用那边（另一个 isolate）跑，再画。
  Future<void> run(WidgetTester tester, bool Function() ok) async {
    for (var i = 0; i < 100 && !ok(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ok(), isTrue, reason: '等了 2 秒还没变');
    // 走完转场。
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  bool see(String text) => find.text(text).evaluate().isNotEmpty;

  Future<void> show(WidgetTester tester, {Widget? home, bool dark = false}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [capabilityRegistryProvider.overrideWithValue(registry)],
        child: MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(dark ? Brightness.dark : Brightness.light),
          builder: (context, child) => RepaintBoundary(
            key: const ValueKey('shot'),
            child: PluginHost(kernel: kernel, child: child!),
          ),
          home: home ?? AppPages.card(const _Native()),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_shots == null) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  testWidgets('整页替换校园卡：有自己的状态、压下一页，停用后恢复', (tester) async {
    if (_shots != null) await _fonts();
    await tester.runAsync(() => kernel.install(plugin()));
    await show(tester);
    await run(tester, () => see('东区食堂'));
    expect(see('¥1457.50'), isTrue);
    expect(_Native.built, 0, reason: '整页换掉时原来的页面不建，也就不取数');
    await shot(tester, 'card-replaced');

    await tester.tap(find.text('本月已用'));
    await run(tester, () => see('¥42.50'));

    await tester.tap(find.byIcon(Icons.settings_outlined).evaluate().isEmpty
        ? find.byTooltip('预算')
        : find.byIcon(Icons.settings_outlined));
    await run(tester, () => find.byType(TextField).evaluate().isNotEmpty);
    await tester.enterText(find.byType(TextField), '1000');
    await run(tester, () => true);
    await shot(tester, 'card-budget');
    await tester.tap(find.text('保存'));
    await run(tester, () => find.byType(TextField).evaluate().isEmpty);
    await tester.tap(find.text('本月剩余'));
    await run(tester, () => see('¥957.50'));
    expect(store['settings'], {'budget': 1000, 'original': false});

    // 停用：当场回到原来的页面。
    await tester.runAsync(() => kernel.uninstall(cardHomeApp.caller));
    await run(tester, () => see('原来的页 0'));
    expect(see('东区食堂'), isFalse);
    await shot(tester, 'card-restored');

    // 再启用，原来的页面让位。
    await tester.runAsync(() => kernel.install(plugin()));
    await run(tester, () => see('¥957.50'));
  });

  testWidgets('应用交回 Original：就是原来那页；在应用自己的页面里改设置，接管的页面跟着变', (tester) async {
    store = {'settings': {'budget': 1500, 'original': true}};
    await tester.runAsync(() => kernel.install(plugin()));
    await show(tester);
    await run(tester, () => see('原来的页 0'));
    await tester.tap(find.text('原来的页 0'));
    await tester.pump();
    expect(see('原来的页 1'), isTrue, reason: '原来的页面照常能用');

    // 应用自己的界面开在上面：同一份引擎、同一份数据。
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(MaterialPageRoute<void>(builder: (_) => const MiniAppScreen(app: cardHomeApp)));
    await run(tester, () => see('使用原校园卡页'));
    await tester.tap(find.byType(Switch));
    await run(tester, () => (store['settings']! as Map)['original'] == false);
    nav.pop();
    await run(tester, () => see('东区食堂'));
    expect(see('原来的页 1'), isFalse);
  });

  testWidgets('应用出错：画原来的页面，记一次错', (tester) async {
    final dir = Directory.systemTemp.createTempSync('page');
    addTearDown(() => dir.deleteSync(recursive: true));
    final good = File(cardHomeApp.bundlePath!).readAsStringSync();
    // 接管的那一页一画就抛。
    final bad = File('${dir.path}/bad.js')
      ..writeAsStringSync("$good\nrucgo.page('page.card@1', function () { throw new Error('坏了'); });");
    final app = MiniAppManifest(
      id: 'bad',
      name: '坏的',
      icon: Icons.error,
      scopes: const {'store', 'card:read'},
      bundlePath: bad.path,
      changesApp: true,
    );
    final disabled = <String>[];
    kernel.onAutoDisabled = (id, _) => disabled.add(id);
    await tester.runAsync(() => kernel.install(plugin(app: app)));
    for (var i = 0; i < 3; i++) {
      await show(tester, home: AppPages.card(const _Native()));
      await run(tester, () => see('原来的页 0'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
    expect(disabled, [app.caller], reason: '连着三次打开都出错就停用');
  });

  test('打开登记过的页面都经过 AppPages', () {
    // AppPages 里每一页对应的组件。
    final wrapped = RegExp(r'AppPages\.\w+(?:\.of)?\(\s*(?:const )?(\w+Page)\(');
    final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    final sources = {for (final f in files) f.path: f.readAsStringSync()};
    final pages = {for (final s in sources.values) for (final m in wrapped.allMatches(s)) m[1]!};
    // 作业的两种页面读出内容以后自己包。
    final inside = {
      for (final s in sources.values)
        for (final m in RegExp(r'AppPages\.(handin|homework)\.of\(').allMatches(s)) m[1]!,
    };
    expect(inside, {'handin', 'homework'});
    expect(pages.length + inside.length, AppPages.all.length);
    // 换掉整页的自带插件：它自己就包在那一页的 AppPages 上，再经一次会没完没了地包下去。
    const replaces = {'lib/plugins/builtin/one_chat/one_chat_plugin.dart：AssistantPage'};
    final missed = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      for (final page in pages) {
        for (final m in RegExp('(?<![\\w.])(?:const )?$page\\((?!\\{)').allMatches(source)) {
          final before = source.substring(0, m.start).trimRight();
          if (!RegExp(r'AppPages\.\w+(?:\.of)?\($').hasMatch(before) && !source.substring(m.start).startsWith('const $page({')) {
            missed.add('$path：$page');
          }
        }
      }
    }
    expect(missed.toSet(), replaces);
    expect(missed.length, replaces.length);
  });
}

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
