// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/miniapp/places_test.dart
//
// 设置 › 迷你应用 › 应用的改动：每一处由谁提供、被谁改着。给 MINIAPP_SHOTS 和 FLUTTER_ROOT 就出截图。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/builder/app_look.dart' show changeNames;
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/manage/places.dart';
import 'package:rucgo/miniapp/manage/places_page.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/kernel.dart' show PluginState;
import 'package:rucgo/plugins/replaceable.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/ui/settings/plugins_page.dart';

import '../support/reminders.dart' show MemoryPrefs;
import 'example_apps.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async =>
      (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  test('开放的每一处都归到一类，一处不漏', () {
    for (final id in [...replaceablePlugins.keys, ...changeNames.keys]) {
      // 归到「页面与列表」的只能是页面或列表项，别的说明漏了分类。
      if (PlaceArea.of(id) == PlaceArea.pages) {
        expect(changeNames.containsKey(id) && !id.startsWith('data.') && !id.startsWith('action.'), isTrue, reason: id);
      }
    }
  });

  testWidgets('看得到每一处由谁提供、被谁改着，停用后变回自带', (tester) async {
    late final Directory dir;
    await tester.runAsync(() async {
      if (_shots != null) await _fonts();
      dir = await Directory.systemTemp.createTemp('places');
      await allowExamples();
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    UserApps.installed = const [earlyApp, absencesApp, myExamsApp];
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        warmHooksProvider.overrideWithValue(false),
      ],
    );
    c.listen(appPlacesProvider, (_, _) {});

    Future<void> show(Widget page) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            key: ValueKey(page.runtimeType),
            debugShowCheckedModeBanner: false,
            theme: rucTheme(Brightness.light),
            home: page,
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 16; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> shot(String name) async {
      if (_shots == null) return;
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_shots/places-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    Future<void> tap(String text) async {
      await Scrollable.ensureVisible(tester.element(find.text(text).last), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(find.text(text).last);
      await settle();
    }

    Future<void> back() async {
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await settle();
    }

    await show(const AppPlacesPage());
    await settle();
    // 三个应用都起好。
    for (var i = 0; i < 20; i++) {
      final apps = {for (final p in c.read(appPlacesProvider)) ...p.apps.keys};
      if (apps.length == 3 && c.read(pluginKernelProvider).inspect().every((p) => p.state != PluginState.starting)) break;
      await settle();
    }
    final places = c.read(appPlacesProvider);
    AppPlace place(PlaceArea area, String name) =>
        c.read(appPlacesProvider).singleWhere((p) => p.area == area && p.name == name);
    expect(place(PlaceArea.services, '服务页的「考试安排」').provider, myExamsApp);
    expect(place(PlaceArea.agenda, '日程').apps.keys, containsAll([earlyApp, absencesApp]));
    expect(places.where((p) => !p.changed), isNotEmpty);
    expect(find.text('由「我的考试」提供'), findsWidgets);
    await shot('all');

    // 几个应用都改着的一处：先列出来。
    await tap('日程');
    await shot('place');
    expect(find.text('提供者'), findsOneWidget);
    expect(find.text('RUCGo 自带'), findsOneWidget);
    expect(find.text('缺勤记录'), findsOneWidget);
    await back();

    await tap('服务页');
    expect(find.text('自带'), findsOneWidget);
    expect(find.text('由「我的考试」提供'), findsOneWidget);
    await shot('area');
    await back();

    await tester.runAsync(() => PluginSwitches.set(myExamsApp.caller, false));
    await settle();
    expect(find.text('由「我的考试」提供'), findsNothing);
    expect(place(PlaceArea.services, '服务页的「考试安排」').changed, isFalse);

    // 开发者模式里全部插件都列得出来。
    await show(const PluginsPage());
    await settle();
    await shot('plugins');
    await tester.scrollUntilVisible(find.text('school.data'), 600, scrollable: find.byType(Scrollable).first);
    await tap('school.data');
    expect(find.text('运行中'), findsOneWidget);
    await shot('plugin');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      UserApps.installed = const [];
      await PluginSwitches.forget(myExamsApp.caller);
      c.dispose();
      MiniAppHosts.stopAll();
      await pumpEventQueue();
      await dir.delete(recursive: true);
    });
  });
}
