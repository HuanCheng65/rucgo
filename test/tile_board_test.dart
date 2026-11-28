import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/ui/today/tiles/tile_board.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只记在内存里的设置存储。
class _Prefs implements SharedPreferencesWithCache {
  final values = <String, Object>{};

  @override
  String? getString(String key) => values[key] as String?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('磁贴不该用到 ${invocation.memberName}');
}

TileSlot _slot(String id, int x, int y, int w, int h) =>
    TileSlot(key: id, members: [id], rect: GridRect(id, x, y, w, h));

/// 只放不取数的磁贴（成绩、预约空间、扫一扫），网格宽 350，一格连空隙 90。
const _step = 90.0;

Future<ProviderContainer> _show(WidgetTester tester,
    {required bool editing, VoidCallback? onEdit}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final prefs = _Prefs()
    ..values[todayTilesKey] = jsonEncode([
      for (final s in [
        _slot('grades', 0, 0, 1, 1),
        _slot('booking', 1, 0, 1, 1),
        _slot('scan', 0, 1, 2, 2),
      ])
        s.toJson(),
    ]);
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
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TileBoard(
              nav: TodayNav(openCard: () {}, openTimetable: () {}),
              editing: editing,
              onEdit: onEdit ?? () {},
            ),
          ],
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return container;
}

GridRect _rect(ProviderContainer container, String key) =>
    container.read(todayTilesProvider).firstWhere((s) => s.key == key).rect;

void main() {
  testWidgets('编辑时拖动一块，松手后存下新位置', (tester) async {
    final container = await _show(tester, editing: true);

    await tester.drag(find.text('成绩'), const Offset(_step * 3, 0));
    await tester.pumpAndSettle();

    expect(_rect(container, 'grades'), const GridRect('grades', 3, 0, 1, 1));
    // 成绩挪走以后，预约空间留在原处，扫一扫也不动。
    expect(_rect(container, 'booking'), const GridRect('booking', 1, 0, 1, 1));
  });

  testWidgets('拖动中途出帧，磁贴仍跟着手指走', (tester) async {
    final container = await _show(tester, editing: true);

    // 真手指每挪一下之间都会出帧；拖起来那一帧不能把手势弄丢。
    final gesture = await tester.startGesture(tester.getCenter(find.text('成绩')));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(_step / 2, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_rect(container, 'grades'), const GridRect('grades', 3, 0, 1, 1));
  });

  testWidgets('拖右下角改大小，压到的往下让', (tester) async {
    final container = await _show(tester, editing: true);
    final handles = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_ResizeHandle');
    expect(handles, findsNWidgets(3));

    await tester.drag(handles.first, const Offset(_step * 3, _step * 3));
    await tester.pumpAndSettle();

    // 成绩最大 2×2：拖得再远也只到这么大。
    expect(_rect(container, 'grades'), const GridRect('grades', 0, 0, 2, 2));
    expect(_rect(container, 'booking').y, greaterThanOrEqualTo(0));
    expect(_rect(container, 'scan').y, 2);
  });

  testWidgets('点左上角移除', (tester) async {
    final container = await _show(tester, editing: true);

    await tester.tap(find.bySemanticsLabel('移除').first);
    await tester.pumpAndSettle();

    expect(container.read(todayTilesProvider).map((s) => s.key), ['booking', 'scan']);
  });

  testWidgets('看的时候长按进入编辑，没有移除与拖柄', (tester) async {
    var entered = false;
    await _show(tester, editing: false, onEdit: () => entered = true);
    expect(find.bySemanticsLabel('移除'), findsNothing);

    await tester.longPress(find.text('成绩'));
    await tester.pumpAndSettle();
    expect(entered, isTrue);
  });
}
