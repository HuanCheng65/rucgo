import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/entries.dart';
import 'package:rucgo/ui/services/features.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

MiniAppManifest _app(String id) =>
    MiniAppManifest(id: id, name: '应用 $id', icon: Icons.apps, scopes: const {}, bundlePath: '/nowhere/$id.js');

void _install(List<MiniAppManifest> apps) {
  UserApps.installed = apps;
  UserApps.changes.value++;
}

void main() {
  late ProviderContainer c;
  setUp(() {
    _install(const []);
    c = ProviderContainer();
  });
  tearDown(() {
    c.dispose();
    _install(const []);
  });

  test('没装应用时就是 App 自带的那些，顺序不变', () {
    final entries = c.read(appEntriesProvider);
    expect(entries.tiles, builtinTiles);
    expect(entries.features, builtinFeatures);
    expect(entries.mine, isEmpty);
  });

  test('用户的应用排在后面，跟着装、删走，当场就能找到', () {
    final entries = c.read(appEntriesProvider);
    _install([_app('b'), _app('a')]);
    // 没等任何一帧，手上这个就读得到。
    expect(entries.tiles.map((t) => t.id), [...builtinTiles.map((t) => t.id), 'app:b', 'app:a']);
    expect(entries.mine.map((f) => f.id), ['app:b', 'app:a']);
    // Remi 提示里列的功能不含用户的应用：前缀缓存靠它不变。
    expect(entries.featuresFor(StudyLevel.undergraduate), [for (final f in builtinFeatures) if (f.listed) f]);
    expect(entries.tile('app:a').label, isNotNull);

    _install([_app('a')]);
    expect(entries.mine.map((f) => f.id), ['app:a']);
    expect(entries.tile('app:b').open, isNotNull, reason: '布局里还留着的画成占位');
    expect(() => entries.tile('nope'), throwsStateError);
  });

  test('列表变了换一个新的；别的插件变了不牵连', () async {
    var changes = 0;
    c.listen(appEntriesProvider, (_, _) => changes++);
    _install([_app('a')]);
    await pumpEventQueue();
    expect(changes, 1);
    c.read(pluginKernelProvider).touch();
    await pumpEventQueue();
    expect(changes, 1);
  });
}
