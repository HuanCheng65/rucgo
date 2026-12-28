import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Prefs implements SharedPreferencesWithCache {
  _Prefs(this.values);

  final Map<String, Object> values;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('磁贴布局不该用到 ${invocation.memberName}');
}

TileSlot _slot(String key, List<String> members, int x, int y) =>
    TileSlot(key: key, members: members, rect: GridRect(key, x, y, 2, 2));

void main() {
  late ProviderContainer container;
  late TodayTilesNotifier tiles;
  late TileConfigNotifier configs;

  setUp(() {
    container = ProviderContainer(overrides: [
      preferencesProvider.overrideWithValue(_Prefs({
        todayTilesKey: jsonEncode([
          for (final s in [_slot('a', ['power'], 0, 0), _slot('b', ['balance'], 2, 0)]) s.toJson(),
        ]),
      })),
    ]);
    addTearDown(container.dispose);
    tiles = container.read(todayTilesProvider.notifier);
    configs = container.read(tileConfigProvider.notifier);
  });

  test('叠上去、移出来，设置跟着这一层走', () async {
    await configs.set('a', 'power', 'alertBelow', '20');

    await tiles.stack('a', 'b');
    expect(configs.valuesOf('b', 'power'), {'alertBelow': '20'});
    expect(configs.valuesOf('a', 'power'), isEmpty);

    await tiles.takeOut('b', 'power', w: 2, h: 2);
    final out = container.read(todayTilesProvider).firstWhere((s) => s.members.single == 'power').key;
    expect(configs.valuesOf(out, 'power'), {'alertBelow': '20'});
    expect(configs.valuesOf('b', 'power'), isEmpty);
  });

  test('叠放里拖动调整顺序', () async {
    await tiles.stack('a', 'b');
    await tiles.stack(await tiles.add('grades', w: 2, h: 2), 'b');
    List<String> members() => container.read(todayTilesProvider).single.members;
    expect(members(), ['balance', 'power', 'grades']);

    await tiles.reorder('b', 2, 0);
    expect(members(), ['grades', 'balance', 'power']);
    await tiles.reorder('b', 1, 2);
    expect(members(), ['grades', 'power', 'balance']);
  });

  test('移除了，设置不再留着', () async {
    await configs.set('a', 'power', 'alertBelow', '5');

    await tiles.remove('a', 'power');
    expect(container.read(tileConfigProvider), isEmpty);
  });

  test('移除能撤销：布局与设置都回来；之后又动过布局的，只放回这一块', () async {
    await configs.set('a', 'power', 'alertBelow', '5');
    final before = container.read(todayTilesProvider).map((s) => s.toJson()).toList();
    final undo = await tiles.remove('a', 'power');
    await undo();
    expect(container.read(todayTilesProvider).map((s) => s.toJson()).toList(), before);
    expect(configs.valuesOf('a', 'power')['alertBelow'], '5');

    final later = await tiles.remove('a', 'power');
    await tiles.add('grades', w: 2, h: 2);
    await later();
    final members = [for (final s in container.read(todayTilesProvider)) ...s.members];
    expect(members, unorderedEquals(['power', 'balance', 'grades']));
  });

  test('恢复默认布局能撤销', () async {
    final undo = await tiles.reset();
    expect(container.read(todayTilesProvider), defaultTodayTiles);
    await undo();
    expect(container.read(todayTilesProvider).map((s) => s.key), ['a', 'b']);
  });

  test('默认布局里有一条智能叠放：周次在上，新成绩、评教在下', () {
    final smart = defaultTodayTiles.firstWhere((s) => s.members.length > 1);
    expect(smart.members, ['week', 'newGrades', 'evaluation']);
  });
}
