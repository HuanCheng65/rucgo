// 取快递（第一个迷你应用）：用假的短信、通知、存储跑一遍。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'example_apps.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/device/sms.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/app_view.dart';
import 'package:rucgo/miniapp/tile_view.dart';
import 'package:rucgo/ui/today/tiles/tile_surface.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

class _Caller implements CapabilityCaller {
  @override
  String get id => parcelsApp.caller;
  @override
  String get name => parcelsApp.name;
  @override
  Set<String> get scopes => parcelsApp.scopes;
  @override
  Future<bool> confirm(Capability capability, String summary) async => true;
}

class _Notifier implements CallerNotifier {
  final shown = <int, String>{};
  final buttons = <int, List<String>>{};
  final scheduled = <int, DateTime>{};

  @override
  Future<void> show(
    int id,
    String title,
    String body, {
    required bool pinned,
    required String payload,
    required NotifyChannel channel,
    List<NotifyAction> actions = const [],
  }) async {
    shown[id] = '${channel.name}|$title|$body';
    buttons[id] = [for (final a in actions) '${a.id} ${a.label}'];
  }

  @override
  Future<void> schedule(
    int id,
    DateTime at,
    String title,
    String body, {
    required String payload,
    required NotifyChannel channel,
    List<NotifyAction> actions = const [],
  }) async {
    scheduled[id] = at;
    buttons[id] = [for (final a in actions) '${a.id} ${a.label}'];
  }

  @override
  Future<void> cancel(int id) async {
    shown.remove(id);
    scheduled.remove(id);
  }
}

class _Inbox implements SmsInbox {
  final watched = <String>[];

  @override
  Future<void> unwatch(String app) async {}

  @override
  Future<void> watch(String app, List<String> keywords) async => watched
    ..clear()
    ..addAll(keywords);

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<List<SmsMessage>> list({DateTime? since, required int limit}) async {
    final now = DateTime.now();
    final tomorrow = now.add(const Duration(days: 1));
    return [
      SmsMessage(id: '3', from: '106', body: '【菜鸟驿站】您的包裹3-1-0442已取件，感谢使用。', at: now.subtract(const Duration(hours: 1))),
      SmsMessage(
        id: '2',
        from: '106',
        body: '【丰巢】您的快递已存入知行楼3号丰巢柜，取件码12345678，请于${tomorrow.month}月${tomorrow.day}日18:00前取件。',
        at: now.subtract(const Duration(hours: 2)),
      ),
      SmsMessage(
        id: '1',
        from: '106',
        body: '【菜鸟驿站】您的中通包裹已到中国人民大学东门菜鸟驿站，请凭6-2-3017及时取件。',
        at: now.subtract(const Duration(hours: 3)),
      ),
      SmsMessage(
        id: '0',
        from: '106',
        body: '【京东快递】您的订单已到达品园京东派送点，取件码：3-1-0442。',
        at: now.subtract(const Duration(hours: 5)),
      ),
      SmsMessage(id: '9', from: '955', body: '您的验证码是 123456', at: now),
    ].take(limit).toList();
  }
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

/// 把存下来的磁贴按 1×1、2×1、2×2、4×2 排在一起截一张。
Future<void> _tiles(WidgetTester tester, PublishedTile tile, String name) async {
  const cell = 80.0, gap = 10.0;
  Widget one(int w, int h) => SizedBox(
        width: cell * w + gap * (w - 1),
        height: cell * h + gap * (h - 1),
        child: TileLevelScope(
          level: miniTileLevel(tile.forSize(w, h)),
          child: MiniAppTileView(extent: TileExtent(w, h), tree: tile.forSize(w, h)!, onAction: (_) {}),
        ),
      );
  await tester.pumpWidget(RepaintBoundary(
    key: const ValueKey('shot'),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(spacing: gap, runSpacing: gap, children: [one(1, 1), one(2, 1), one(2, 2), one(4, 2)]),
        ),
      ),
    ),
  ));
  await tester.pump();
  await _shot(tester, name);
}

void main() {
  setUp(allowExamples);

  testWidgets('读短信、置顶取件码、标记已取', (tester) async {
    await tester.runAsync(_fonts);
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('parcels'));
    addTearDown(() => dir!.delete(recursive: true));
    final notifier = _Notifier();
    final registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => dir!)),
      ...notifyCapabilities(notifier),
      ...smsCapabilities(_Inbox()),
      ...tileCapabilities(TileStore(() async => dir!)),
      Capability(
        name: 'device.clipboard.write',
        version: 1,
        consequence: Consequence.local,
        scope: 'clipboard',
        description: '',
        run: (_, _) async => null,
      ),
    ]);
    final caller = _Caller();
    final actions = StreamController<String>.broadcast();
    addTearDown(actions.close);
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final view = RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: rucTheme(Brightness.light),
          home: MiniAppView(
            title: '取快递',
            runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
            bundle: File('test/fixtures/miniapps/parcels.js').readAsStringSync(),
            capabilities: (name, args) => registry.call(name, args, caller),
            onLog: (level, message) => debugPrint('[$level] $message'),
            actions: actions.stream,
          ),
        ),
      );
    await tester.pumpWidget(view);
    await _settle(tester);

    // 3-1-0442 到了又取了，剩两件；先到期的丰巢排在最上面。
    expect(find.text('待取 2'), findsOneWidget);
    expect(find.text('12345678'), findsWidgets);
    expect(find.text('6-2-3017'), findsWidgets);
    expect(find.text('3-1-0442'), findsNothing);
    expect(notifier.shown.values, unorderedEquals(['新到快递|12345678|知行楼3号丰巢柜，明天 18:00 前', '新到快递|6-2-3017|东门菜鸟驿站']));
    expect(notifier.scheduled, hasLength(1));
    expect(notifier.buttons[notificationId('app:parcels', 'due-sms2')], ['due-sms2#0 已取']);
    await _shot(tester, 'parcels');

    // 磁贴：每种尺寸各一份，存下来；先到期的那件在最上面。
    PublishedTile? published;
    for (var i = 0; i < 20 && published == null; i++) {
      await _settle(tester);
      published = await tester.runAsync<PublishedTile?>(() => TileStore(() async => dir!).read('app:parcels'));
    }
    expect(published!.sizes.keys, containsAll(['1x1', '2x1', '2x2', '4x2']));
    await _tiles(tester, published, 'tiles-two');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(view);
    await _settle(tester);

    // 左滑一点停在露出「已取」的位置，点它。
    await tester.drag(find.text('6-2-3017').last, const Offset(-80, 0));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (i % 6 == 0) await _shot(tester, 'parcels-swipe-$i');
    }
    await _shot(tester, 'parcels-open');
    await tester.tap(find.text('已取').last);
    await _settle(tester);
    expect(find.text('待取 1'), findsOneWidget);
    expect(notifier.shown.values, ['新到快递|12345678|知行楼3号丰巢柜，明天 18:00 前']);

    // 在截止提醒上点「已取」。
    actions.add('due-sms2#0');
    await _settle(tester);
    expect(find.text('暂无待取快递'), findsOneWidget);
    expect(notifier.shown, isEmpty);
    expect(notifier.scheduled, isEmpty);

    await tester.tap(find.text('历史'));
    await _settle(tester);
    expect(find.text('6-2-3017'), findsOneWidget);
    expect(find.text('12345678'), findsOneWidget);
    await _shot(tester, 'parcels-done');

    // 设置是压上去的下一页：点右上角进去，改了再用返回退出来。
    await tester.tap(find.byTooltip('设置'));
    await _settle(tester);
    expect(find.text('截止当天提醒时间'), findsOneWidget);
    await _shot(tester, 'parcels-settings');
    await tester.pageBack();
    await _settle(tester);
    expect(find.text('截止当天提醒时间'), findsNothing);
    expect(find.text('粘贴短信'), findsOneWidget);
    await tester.tap(find.byTooltip('设置'));
    await _settle(tester);
    expect(find.text('截止当天提醒时间'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
