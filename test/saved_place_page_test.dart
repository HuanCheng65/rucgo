import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/campus_places.dart' show LngLat;
import 'package:rucgo/agent/places/saved_places.dart';
import 'package:rucgo/design/components.dart' show RucButton;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant_config.dart' show secretStoreProvider;
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/saved_places.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/assistant/amap_settings_page.dart';
import 'package:rucgo/ui/settings/saved_place_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/reminders.dart' show MemoryPrefs;
import 'voice/fake_voice.dart' show MemorySecrets;

/// 用带名单的真存储：常用地点的键得在设置存储的名单里。
void main() {
  Future<ProviderContainer> show(WidgetTester tester, {SavedPlace? initial}) async {
    tester.view.physicalSize = const Size(390 * 3, 1600 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      resolvedPlacesProvider.overrideWith((ref) async => const []),
      secretStoreProvider.overrideWithValue(MemorySecrets()),
    ]);
    addTearDown(container.dispose);
    if (initial != null) await container.read(savedPlacesProvider.notifier).save(initial);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: rucTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(onPressed: () => SavedPlacePage.open(context, initial: initial), child: const Text('open')),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('没填全也能按保存：写还差什么；返回后填的还在，提示条能接着填', (tester) async {
    final container = await show(tester);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('还差 名称、地点'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '实验室');
    await tester.pumpAndSettle();
    expect(find.text('还差 地点'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(container.read(savedPlacesProvider), isEmpty);
    await tester.tap(find.byType(SnackBarAction));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, '实验室');
  });

  testWidgets('没填高德 Key：那一行点了直接去填', (tester) async {
    await show(tester);
    await tester.ensureVisible(find.text('填写高德地图 Key'));
    await tester.tap(find.text('填写高德地图 Key'));
    await tester.pumpAndSettle();
    expect(find.byType(AmapSettingsPage), findsOneWidget);
  });

  testWidgets('删除直接删，能撤销', (tester) async {
    const place = SavedPlace(id: 'p1', label: '实验室', icon: PlaceIcon.lab, hue: 1,
        spot: SavedSpot(name: '立德楼', location: LngLat(116.31, 39.97), campusId: 'lide'));
    final container = await show(tester, initial: place);
    await tester.tap(find.byWidgetPredicate((w) => w is RucButton && w.danger));
    await tester.pumpAndSettle();
    expect(container.read(savedPlacesProvider), isEmpty);
    expect(find.text('已删除「实验室」'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(savedPlacesProvider).single.label, '实验室');
  });

  testWidgets('添加地点：选好名字与地点，按保存存下并返回', (tester) async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    final prefs = await tester.runAsync(() => SharedPreferencesWithCache.create(
          cacheOptions: SharedPreferencesWithCacheOptions(allowList: SettingKeys.all),
        ));
    final container = ProviderContainer(overrides: [
      preferencesProvider.overrideWithValue(prefs!),
      resolvedPlacesProvider.overrideWith((ref) async => const []),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: rucTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SavedPlacePage())),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('实验室'));
    await tester.enterText(find.byType(TextField).at(1), '立德');
    for (var i = 0; i < 20 && find.text('立德楼').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.tap(find.text('立德楼'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('open'), findsOneWidget);
    final saved = container.read(savedPlacesProvider);
    expect(saved.single.label, '实验室');
    expect(saved.single.spot!.campusId, 'lide');
    expect(saved.single.icon, PlaceIcon.lab);
    // 改一项：按编号换掉原来那一项，不多出一项。
    await tester.runAsync(() => container.read(savedPlacesProvider.notifier).save(saved.single.copyWith(note: '7 层')));
    expect(container.read(savedPlacesProvider).single.note, '7 层');
  });
}
