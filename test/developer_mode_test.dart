import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/developer_mode.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/settings/about_page.dart';
import 'package:rucgo/ui/settings/debug_page.dart';

import 'support/reminders.dart' show MemoryPrefs;

Widget _app(MemoryPrefs prefs) => ProviderScope(
  retry: (_, _) => null,
  overrides: [
    preferencesProvider.overrideWithValue(prefs),
    appVersionProvider.overrideWith(
      (ref) async => PackageInfo(
        appName: 'RUCGo',
        packageName: 'top.huanchengfly.rucgo',
        version: '0.1.0-beta.8+abcdef0',
        buildNumber: '12008',
      ),
    ),
    currentReleaseNotesProvider.overrideWith((ref) async => const []),
    currentWhatsNewProvider.overrideWith((ref) async => null),
  ],
  child: MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    locale: const Locale('zh'),
    theme: rucTheme(Brightness.light),
    home: const AboutPage(),
  ),
);

void main() {
  final version = find.text('版本 0.1.0-beta.8+abcdef0');

  testWidgets('平时「关于」页没有调试入口；连点版本号 7 下开启，第 4 下起提示还差几下', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs();
    await tester.pumpWidget(_app(prefs));
    await tester.pumpAndSettle();
    expect(find.text('调试'), findsNothing);

    for (var i = 1; i <= 3; i++) {
      await tester.tap(version);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('再点'), findsNothing);
    await tester.tap(version);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('再点 3 次开启开发者模式'), findsOneWidget);
    for (var i = 5; i <= 7; i++) {
      await tester.tap(version);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('已开启开发者模式'), findsOneWidget);
    expect(prefs.values[DeveloperKeys.mode], isTrue);
    expect(find.text('调试'), findsOneWidget);
  });

  testWidgets('两下之间隔太久重新数', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs();
    await tester.pumpWidget(_app(prefs));
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await tester.tap(version);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2100)),
    );
    for (var i = 0; i < 2; i++) {
      await tester.tap(version);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(prefs.values[DeveloperKeys.mode], isNull);
  });

  testWidgets('开着时记在本机：重开还在；调试页关掉开关回到「关于」，入口消失', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs({DeveloperKeys.mode: true});
    await tester.pumpWidget(_app(prefs));
    await tester.pumpAndSettle();
    await tester.tap(find.text('调试'));
    await tester.pumpAndSettle();
    expect(find.byType(DebugPage), findsOneWidget);

    await tester.tap(find.text('开发者模式'));
    await tester.pumpAndSettle();
    expect(find.byType(DebugPage), findsNothing);
    expect(find.text('调试'), findsNothing);
    expect(prefs.values[DeveloperKeys.mode], isFalse);
  });
}
