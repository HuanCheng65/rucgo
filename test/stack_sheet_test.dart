import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/ui/today/tiles/stack_sheet.dart';

import 'support/reminders.dart';

void main() {
  /// 一块叠了三层的叠放（成绩、预约空间、扫一扫，都不取数），打开它的面板。
  Future<ProviderContainer> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs({
      todayTilesKey: jsonEncode([
        const TileSlot(
          key: 'grades',
          members: ['grades', 'booking', 'scan'],
          rect: GridRect('grades', 0, 0, 2, 2),
        ).toJson(),
      ]),
    });
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [preferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => StackSheet.open(context, 'grades'),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('一层的「⋯」：移除这一层，菜单随这一行一起收走', (tester) async {
    final container = await open(tester);
    await tester.tap(find.byTooltip('更多').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();

    expect(container.read(todayTilesProvider).single.members, ['booking', 'scan']);
    expect(find.text('移除'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('移出叠放到只剩一层：面板自己关掉', (tester) async {
    final container = await open(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('更多').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('移出叠放'));
      await tester.pumpAndSettle();
    }

    final stacked = container.read(todayTilesProvider).where((s) => s.members.length > 1);
    expect(stacked, isEmpty);
    expect(find.byType(StackSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
