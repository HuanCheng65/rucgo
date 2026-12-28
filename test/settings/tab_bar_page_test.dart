import 'dart:io';
import 'dart:ui' as ui;

import '../miniapp/example_apps.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/state/shell_tabs.dart';
import 'package:rucgo/ui/settings/tab_bar_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  testWidgets('设置 › 底栏：− 拿掉、+ 加上，中间最多两格，存进设置', (tester) async {
    if (_shots != null) {
      await tester.runAsync(() async {
        Future<void> load(String family, String path) async =>
            (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
        await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
        await load('Manrope', 'assets/fonts/Manrope.ttf');
        await load('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
      });
    }
    // 没有内置应用：装一个示例应用，看它出现在「应用」组里。
    UserApps.installed = const [parcelsApp];
    addTearDown(() => UserApps.installed = const []);
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    final prefs = (await tester.runAsync(() => SharedPreferencesWithCache.create(
          cacheOptions: SharedPreferencesWithCacheOptions(allowList: SettingKeys.all),
        )))!;
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [preferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(Brightness.light),
          home: const TabBarSettingsPage(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(container.read(shellTabsProvider), ['timetable', 'card']);
    await _shot(tester, 'tabbar-default');

    // 满了：点「取快递」不加，页面上写着为什么。
    expect(find.text('最多放 2 项，请先移除 1 项再添加'), findsOneWidget);
    await tester.tap(find.text('取快递').last);
    await tester.pump();
    expect(container.read(shellTabsProvider), ['timetable', 'card']);

    // 拿掉日程，再加取快递。上面的底栏里「校园卡」滑到新位置，不跳。
    double card() => tester.getCenter(find.text('校园卡').first).dx;
    final from = card();
    await tester.tap(find.text('日程').last);
    await tester.pump();
    expect(card(), from);
    await tester.pump(const Duration(milliseconds: 60));
    final midway = card();
    await tester.pumpAndSettle();
    expect(midway, inExclusiveRange(card(), from));
    expect(find.text('最多放 2 项，请先移除 1 项再添加'), findsNothing);
    await tester.tap(find.text('取快递').last);
    await tester.pumpAndSettle();
    expect(container.read(shellTabsProvider), ['card', 'app:parcels']);
    expect(prefs.getString(shellTabsKey), '["card","app:parcels"]');
    await _shot(tester, 'tabbar-changed');

    // 都拿掉：底栏只剩今天和服务。
    await tester.tap(find.text('校园卡').last);
    await tester.pump();
    await tester.tap(find.text('取快递').last);
    await tester.pumpAndSettle();
    expect(container.read(shellTabsProvider), isEmpty);
    await _shot(tester, 'tabbar-empty');
  });
}
