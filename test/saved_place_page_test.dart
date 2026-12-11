import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/saved_places.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/saved_places.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/settings/saved_place_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// 用带名单的真存储：常用地点的键得在设置存储的名单里。
void main() {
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
