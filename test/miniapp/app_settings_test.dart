/// 应用自己的设置页（`settings()`）：从管理页、应用右上角的「⋯」进；没有首页的应用打开就是它。
/// 给 MINIAPP_SHOTS 和 FLUTTER_ROOT 就出截图。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/manage/app_page.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/state/capabilities.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async =>
      (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  testWidgets('管理页与「⋯」里有「设置」；停用了点不了；只有设置页的，打开就是它', (tester) async {
    if (_shots != null) await tester.runAsync(_fonts);
    final dir = Directory.systemTemp.createTempSync('settings');
    addTearDown(() => dir.deleteSync(recursive: true));
    addTearDown(MiniAppHosts.stopAll);
    addTearDown(() => UserApps.installed = const []);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    Future<void> add(String id) {
      final manifest = jsonDecode(File('test/fixtures/miniapps/$id.manifest.json').readAsStringSync()) as Map<String, Object?>;
      return UserApps.install(
        id: id,
        project: 'p-$id',
        version: 1,
        appJson: manifest,
        bundle: File('test/fixtures/miniapps/$id.js').readAsStringSync(),
        declared: {'settings': ?manifest['settings'], 'home': ?manifest['home']},
      );
    }

    await tester.runAsync(() async {
      UserApps.useRoot(dir);
      await add('parcels');
      await add('early');
      await add('haunts');
    });
    MiniAppManifest app(String id) => UserApps.byId(id)!;

    Future<void> settle() async {
      for (var i = 0; i < 24; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> shot(String name) async {
      if (_shots == null) return;
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_shots/app-settings-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    Future<void> show(Widget page) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            capabilityRegistryProvider.overrideWithValue(
              CapabilityRegistry(storeCapabilities(CallerStores(() async => dir))),
            ),
          ],
          child: RepaintBoundary(
            key: const ValueKey('shot'),
            child: MaterialApp(debugShowCheckedModeBanner: false, theme: rucTheme(Brightness.light), home: page),
          ),
        ),
      );
      await settle();
    }

    await show(const MiniAppManagePage(id: 'parcels'));
    await shot('manage');
    await tester.tap(find.text('启用'));
    await settle();
    await tester.tap(find.text('设置'));
    await settle();
    expect(find.text('截止当天提醒时间'), findsNothing);
    await tester.tap(find.text('启用'));
    await settle();
    await tester.tap(find.text('设置'));
    await settle();
    expect(find.text('截止当天提醒时间'), findsOneWidget);
    expect(find.byTooltip('更多'), findsNothing);
    await shot('page');

    await show(const MiniAppManagePage(id: 'haunts'));
    expect(find.text('启用'), findsOneWidget);
    expect(find.text('设置'), findsNothing);

    await show(MiniAppScreen(app: app('parcels')));
    expect(find.text('粘贴短信'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await settle();
    await shot('menu');
    await tester.tap(find.text('设置'));
    await settle();
    expect(find.text('截止当天提醒时间'), findsOneWidget);

    await show(MiniAppScreen(app: app('early')));
    expect(find.text('课表里的早八都会标出'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await settle();
    expect(find.text('管理'), findsOneWidget);
    expect(find.text('设置'), findsNothing);
    await shot('only');
    await tester.pumpWidget(const SizedBox());
  });
}
