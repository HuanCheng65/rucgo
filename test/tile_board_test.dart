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
  List<String>? getStringList(String key) => values[key] as List<String>?;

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
    {required bool editing, VoidCallback? onEdit, double height = 844}) async {
  tester.view.physicalSize = Size(390 * 3, height * 3);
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

/// 这段字外面有没有一层正在淡入或淡出。
bool _fading(WidgetTester tester, String text) => tester
    .widgetList<FadeTransition>(
        find.ancestor(of: find.text(text), matching: find.byType(FadeTransition)))
    .any((f) => f.opacity.value > 0 && f.opacity.value < 1);

GridRect _rect(ProviderContainer container, String key) =>
    container.read(todayTilesProvider).firstWhere((s) => s.key == key).rect;

void main() {
  testWidgets('编辑时拖动一块，松手后存下新位置', (tester) async {
    final container = await _show(tester, editing: true);

    // 编辑时要先按住一小会儿才拖得起来。
    final gesture = await tester.startGesture(tester.getCenter(find.text('成绩')));
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveBy(const Offset(_step * 3, 0));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_rect(container, 'grades'), const GridRect('grades', 3, 0, 1, 1));
    // 成绩挪走以后，预约空间留在原处，扫一扫也不动。
    expect(_rect(container, 'booking'), const GridRect('booking', 1, 0, 1, 1));
  });

  testWidgets('拖动中途出帧，磁贴仍跟着手指走', (tester) async {
    final container = await _show(tester, editing: true);

    // 真手指每挪一下之间都会出帧；拖起来那一帧不能把手势弄丢。
    final gesture = await tester.startGesture(tester.getCenter(find.text('成绩')));
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(_step / 2, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_rect(container, 'grades'), const GridRect('grades', 3, 0, 1, 1));
  });

  testWidgets('编辑时不按住直接划是滚动页面，不是拖磁贴', (tester) async {
    // 屏幕只有 200 高，网格放不下，页面要能滚。
    final container = await _show(tester, editing: true, height: 200);
    final list = tester.state<ScrollableState>(find.byType(Scrollable));

    await tester.dragFrom(const Offset(100, 150), const Offset(0, -120));
    await tester.pumpAndSettle();

    expect(list.position.pixels, greaterThan(0));
    expect(_rect(container, 'scan'), const GridRect('scan', 0, 1, 2, 2));
  });

  testWidgets('看的时候长按进入编辑，松手后磁贴落回原处', (tester) async {
    var editing = false;
    late StateSetter rebuild;
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    final container = await _show(tester, editing: false);
    // 换成能随 onEdit 切到编辑的外壳。
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            rebuild = setState;
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                TileBoard(
                  nav: TodayNav(openCard: () {}, openTimetable: () {}),
                  editing: editing,
                  onEdit: () => rebuild(() => editing = true),
                ),
              ],
            );
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(tester.getCenter(find.text('成绩')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(editing, isTrue);
    await gesture.up();
    await tester.pumpAndSettle();

    // 每块都回到编辑时的样子：都有移除按钮，没有一块还浮着。
    expect(find.bySemanticsLabel('移除'), findsNWidgets(3));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('拖到另一块正中停一会儿，松手就叠上去；点开叠放能移出', (tester) async {
    final container = await _show(tester, editing: true);

    final gesture = await tester.startGesture(tester.getCenter(find.text('成绩')));
    await tester.pump(const Duration(milliseconds: 200));
    final onto = tester.getCenter(find.text('预约空间'));
    final from = tester.getCenter(find.text('成绩'));
    await gesture.moveBy((onto - from) / 2);
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy((onto - from) / 2);
    // 停够半秒才算要叠。
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    // 从松手的地方收进那一块，不先弹回原处。
    final merging = find.byKey(const ValueKey('#leaving:grades'));
    expect((tester.getCenter(merging) - onto).distance, lessThan(20));
    await tester.pumpAndSettle();
    expect(merging, findsNothing);

    final slots = container.read(todayTilesProvider);
    expect(slots.map((s) => s.key), ['booking', 'scan']);
    expect(slots.first.members, ['booking', 'grades']);
    // 叠上去以后翻到刚放上去的那一层。
    expect(find.text('成绩'), findsOneWidget);

    // 编辑时点叠放打开面板，把成绩移出来，又是单独一块。
    await tester.tap(find.text('成绩'));
    await tester.pumpAndSettle();
    expect(find.text('叠放'), findsOneWidget);
    // 成绩是第二层：打开它那一行的「⋯」，选「移出叠放」。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出叠放'));
    await tester.pumpAndSettle();

    expect(container.read(todayTilesProvider).map((s) => s.members), [
      ['booking'],
      ['scan'],
      ['grades'],
    ]);
    expect(find.text('叠放'), findsNothing);
    // 面板自己关掉，底下的网格还在。
    expect(find.byType(TileBoard), findsOneWidget);
  });

  testWidgets('只是路过另一块不会叠上去', (tester) async {
    final container = await _show(tester, editing: true);

    final gesture = await tester.startGesture(tester.getCenter(find.text('成绩')));
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveBy(tester.getCenter(find.text('预约空间')) - tester.getCenter(find.text('成绩')));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    // 落在同样大小的预约空间上：两块对调，没有叠放。
    expect(container.read(todayTilesProvider).every((s) => s.members.length == 1), isTrue);
    expect(_rect(container, 'grades'), const GridRect('grades', 1, 0, 1, 1));
  });

  testWidgets('看的时候左右滑换一层', (tester) async {
    final prefs = _Prefs()
      ..values[todayTilesKey] = jsonEncode([
        TileSlot(key: 'pair', members: const ['grades', 'booking'], rect: const GridRect('pair', 0, 0, 2, 2))
            .toJson(),
      ]);
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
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
                editing: false,
                onEdit: () {},
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('成绩'), findsOneWidget);

    await tester.fling(find.text('成绩'), const Offset(-150, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('预约空间'), findsOneWidget);
    expect(find.text('成绩'), findsNothing);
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

  testWidgets('改大小换了排法：两种样子交替，各按自己的大小排，不挤爆', (tester) async {
    final container = await _show(tester, editing: true);
    final tiles = container.read(todayTilesProvider.notifier);
    await tiles.arrange([
      for (final s in container.read(todayTilesProvider))
        s.key == 'scan' ? s.rect.copyWith(w: 4, h: 2) : s.rect,
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('扫一扫'), findsNWidgets(2));
    await tester.pumpAndSettle();
    expect(find.text('扫一扫'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果：移除一块直接没了，网格直接变矮', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final container = await _show(tester, editing: true);
    final before = tester.getSize(find.byType(TileBoard)).height;
    await container.read(todayTilesProvider.notifier).remove('scan', 'scan');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('扫一扫'), findsNothing);
    expect(tester.getSize(find.byType(TileBoard)).height, lessThan(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('点左上角移除', (tester) async {
    final container = await _show(tester, editing: true);
    final before = _rect(container, 'grades');

    await tester.tap(find.bySemanticsLabel('移除').first);
    await tester.pumpAndSettle();

    expect(container.read(todayTilesProvider).map((s) => s.key), ['booking', 'scan']);

    // 按错了能收回，回到原来的位置。
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(todayTilesProvider).map((s) => s.key), unorderedEquals(['grades', 'booking', 'scan']));
    expect(_rect(container, 'grades'), before);
  });

  testWidgets('看的时候长按进入编辑，没有移除与拖柄', (tester) async {
    var entered = false;
    await _show(tester, editing: false, onEdit: () => entered = true);
    expect(find.bySemanticsLabel('移除'), findsNothing);

    await tester.longPress(find.text('成绩'));
    await tester.pumpAndSettle();
    expect(entered, isTrue);
  });

  testWidgets('移除的一块在原处缩小淡出，加回来的一块长出来', (tester) async {
    final container = await _show(tester, editing: true);
    final tiles = container.read(todayTilesProvider.notifier);

    await tiles.remove('grades', 'grades');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 影子还在，补位的几块已经在动：看得出少了哪一块。
    expect(find.text('成绩'), findsOneWidget);
    expect(_fading(tester, '成绩'), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('成绩'), findsNothing);

    await tiles.add('grades', w: 1, h: 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_fading(tester, '成绩'), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('成绩'), findsOneWidget);
  });
}
