import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/ui/today/tiles/tile_board.dart';
import 'package:rucgo/ui/today/tiles/tile_gallery.dart';
import 'package:rucgo/ui/today/tiles/tile_preview.dart';
import 'package:rucgo/ui/entries.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Prefs implements SharedPreferencesWithCache {
  final values = <String, Object>{};

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('磁贴不该用到 ${invocation.memberName}');
}

/// 网格上只有成绩一块（一格），下面一个按钮打开磁贴库。选中的交给 [chosen]。
Future<ProviderContainer> _show(WidgetTester tester, List<TileChoice?> chosen) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final prefs = _Prefs()
    ..values[todayTilesKey] = jsonEncode([
      TileSlot(key: 'grades', members: const ['grades'], rect: const GridRect('grades', 0, 0, 1, 1))
          .toJson(),
    ]);
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [preferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  final drop = TileDropController();
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => ListView(
            padding: const EdgeInsets.all(20),
            children: [
              TileBoard(
                nav: TodayNav(openCard: () {}, openTimetable: () {}),
                editing: true,
                onEdit: () {},
                drop: drop,
              ),
              const SizedBox(height: 400),
              TextButton(
                onPressed: () async =>
                    chosen.add(await TileGallery.open(context, placed: {'grades'}, drop: drop)),
                child: const Text('open'),
              ),
            ],
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('推荐用示例数据画满；点进去左右滑换尺寸，点添加', (tester) async {
    final chosen = <TileChoice?>[];
    await _show(tester, chosen);

    // 余额、电量是示例数据，不是「加载失败」。
    expect(find.text('¥86.30'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);

    await tester.tap(find.text('一卡通').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('2 × 2 · 2/3'), findsOneWidget);

    // 往左滑一页：下一个尺寸。
    await tester.fling(find.textContaining('2 × 2'), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.textContaining('4 × 2 · 3/3'), findsOneWidget);

    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(chosen.single?.spec.id, 'balance');
    expect((chosen.single?.w, chosen.single?.h), (4, 2));
    expect(chosen.single?.key, isNull);
  });

  testWidgets('分类里列出全部磁贴，点标签跳过去', (tester) async {
    await _show(tester, []);
    await tester.ensureVisible(find.text('校园卡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('校园卡'));
    await tester.pumpAndSettle();
    expect(find.text('5 种磁贴'), findsOneWidget);
    final chips = find.byType(RucChip);
    expect(chips, findsNWidgets(5));

    await tester.tap(find.descendant(of: chips, matching: find.text('校园码')));
    await tester.pumpAndSettle();
    final selected = tester.widgetList<RucChip>(chips).where((c) => c.selected).single;
    expect(selected.label, '校园码');
    expect(find.text('添加'), findsOneWidget);
  });

  testWidgets('迷你应用在自己的分类里，能加到页面上', (tester) async {
    const made = MiniAppManifest(
      id: 'dormpower',
      name: '电费提醒',
      icon: Icons.bolt_outlined,
      scopes: {'tile'},
      description: '电费低于 20 元时提醒',
      bundlePath: '/nowhere/app.js',
    );
    const other = MiniAppManifest(
      id: 'gpa',
      name: '绩点模拟',
      icon: Icons.calculate_outlined,
      scopes: {'tile'},
      bundlePath: '/nowhere/gpa.js',
    );
    UserApps.installed = const [made, other];
    addTearDown(() => UserApps.installed = const []);
    final chosen = <TileChoice?>[];
    await _show(tester, chosen);
    await tester.ensureVisible(find.text('迷你应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('迷你应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(RucChip), matching: find.text('电费提醒')));
    await tester.pumpAndSettle();
    expect(find.text('电费低于 20 元时提醒'), findsWidgets);
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(chosen.single?.spec.id, 'app:dormpower');

    // 应用删了，布局里还留着它：画成占位，不出错。
    expect(ProviderScope.containerOf(tester.element(find.byType(Scaffold).first), listen: false).read(appEntriesProvider).tile('app:gone').label(L10n.of(tester.element(find.byType(Scaffold).first))), '已删除的迷你应用');
  });

  testWidgets('搜索；已在页面上的不能再加', (tester) async {
    await _show(tester, []);
    await tester.enterText(find.byType(TextField), '成绩');
    await tester.pumpAndSettle();
    // 「成绩」与「新成绩」两块。
    await tester.tap(find.text('成绩').last);
    await tester.pumpAndSettle();
    expect(find.text('已在「今天」'), findsOneWidget);
  });

  testWidgets('往下拉一点松手：面板跟手，弹回途中再按住就停在手下，拉够了才关', (tester) async {
    await _show(tester, []);
    final title = find.text('¥86.30');
    final rest = tester.getTopLeft(title).dy;
    final top = tester.getTopLeft(find.byType(TileGallery)).dy;
    // 把手在面板最上面。
    final panel = find.ancestor(of: title, matching: find.byType(AnimatedSlide)).first;
    final grip = Offset(195, tester.getTopLeft(panel).dy + 10);
    expect(grip.dy, greaterThan(top));

    var gesture = await tester.startGesture(grip);
    await gesture.moveBy(const Offset(0, 30));
    await gesture.moveBy(const Offset(0, 50));
    await tester.pump();
    final pulled = tester.getTopLeft(title).dy - rest;
    expect(pulled, greaterThan(40));
    // 停一下再松手，不带速度。
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveBy(Offset.zero, timeStamp: const Duration(seconds: 1));
    await gesture.up(timeStamp: const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final back = tester.getTopLeft(title).dy - rest;
    expect(back, inExclusiveRange(0, pulled));

    gesture = await tester.startGesture(grip + Offset(0, back));
    await tester.pump(const Duration(milliseconds: 100));
    final held = tester.getTopLeft(title).dy;
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(title).dy, held);
    // 没拖就松开：接着弹回去。
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, moreOrLessEquals(rest, epsilon: 0.5));

    await tester.dragFrom(grip, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.byType(TileGallery), findsNothing);
  });

  testWidgets('按住预览拖到页面上，放在松手的地方', (tester) async {
    final chosen = <TileChoice?>[];
    final container = await _show(tester, chosen);
    await tester.tap(find.text('一卡通').last);
    await tester.pumpAndSettle();

    final preview = find.descendant(of: find.byType(PageView), matching: find.byType(TilePreview)).first;
    final gesture = await tester.startGesture(tester.getCenter(preview));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));
    // 网格从 (20, 20) 起，一格连空隙 90：拖到第三列、第一行。
    for (var i = 0; i < 10; i++) {
      await gesture.moveTo(Offset.lerp(tester.getCenter(preview), const Offset(20 + 180 + 80, 20 + 80), (i + 1) / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    // 落位的那一下是定时的，等它走完再看。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    final key = chosen.single!.key!;
    final slot = container.read(todayTilesProvider).firstWhere((s) => s.key == key);
    expect(slot.members, ['balance']);
    expect((slot.rect.x, slot.rect.y, slot.rect.w, slot.rect.h), (2, 0, 2, 2));
  });
}
