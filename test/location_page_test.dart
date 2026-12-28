// ignore_for_file: depend_on_referenced_packages
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/saved_places.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/location.dart';
import 'package:rucgo/state/saved_places.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/ui/settings/location_page.dart';

import 'support/reminders.dart' show MemoryPrefs;

void main() {
  for (final reduced in [false, true]) {
    testWidgets('常用地点删掉一项：${reduced ? '减少动态效果时直接没了' : '在原处收起，收完才拿掉'}', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SavedPlace place(String id, String label) => SavedPlace(id: id, label: label, icon: PlaceIcon.pin, hue: 0);
      var places = [place('1', '实验室'), place('2', '球场')];
      final container = ProviderContainer(retry: (_, _) => null, overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        locationAccessProvider.overrideWith((ref) async => LocationAccess.whileInUse),
        resolvedPlacesProvider.overrideWith((ref) async => places),
        dormPowerProvider.overrideWith((ref) async => throw StateError('测试里不取')),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: rucTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const LocationPage(),
        ),
      ));
      await tester.pumpAndSettle();
      double next() => tester.getRect(find.text('球场')).top;
      final from = next();

      places = [places.last];
      container.invalidate(resolvedPlacesProvider);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final midway = next();
      expect(find.text('实验室'), reduced ? findsNothing : findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('实验室'), findsNothing);
      final to = next();
      expect(to, lessThan(from));
      expect(midway, reduced ? to : allOf(lessThan(from), greaterThan(to)));
    });
  }

  testWidgets('步行时间：没有定位权限就不打开，顶上说明去哪里开；给了权限回来自动打开', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    var access = LocationAccess.denied;
    final container = ProviderContainer(retry: (_, _) => null, overrides: [
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      locationAccessProvider.overrideWith((ref) async => access),
      resolvedPlacesProvider.overrideWith((ref) async => const []),
      dormPowerProvider.overrideWith((ref) async => throw StateError('测试里不取')),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: rucTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const LocationPage(),
      ),
    ));
    await tester.pumpAndSettle();
    final l10n = L10n.of(tester.element(find.byType(LocationPage)));
    final before = container.read(locationSettingsProvider).walkInNow;
    if (before) await container.read(locationSettingsProvider.notifier).setWalkInNow(false);
    await tester.pumpAndSettle();
    expect(find.text(l10n.locationOffTitle), findsNothing);

    await tester.tap(find.text(l10n.locationWalkInNow));
    await tester.pumpAndSettle();
    expect(container.read(locationSettingsProvider).walkInNow, isFalse);
    expect(find.text(l10n.locationOffTitle), findsOneWidget);

    access = LocationAccess.whileInUse;
    container.invalidate(locationAccessProvider);
    await tester.pumpAndSettle();
    expect(container.read(locationSettingsProvider).walkInNow, isTrue);
    expect(find.text(l10n.locationOffTitle), findsNothing);
  });
}
