import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/shell_tabs.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/entries.dart';
import 'package:rucgo/ui/services/features.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/reminders.dart';

MiniAppManifest _app(String id, {Set<String> replaces = const {}}) => MiniAppManifest(
  id: id,
  name: '应用 $id',
  icon: Icons.apps,
  scopes: const {},
  bundlePath: '/nowhere/$id.js',
  replaces: replaces,
);

void _install(List<MiniAppManifest> apps) {
  UserApps.installed = apps;
  UserApps.changes.value++;
}

void main() {
  late ProviderContainer c;
  setUp(() {
    _install(const []);
    c = ProviderContainer(overrides: [preferencesProvider.overrideWithValue(MemoryPrefs())]);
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

  test('代替自带的图标、磁贴、底栏的一格：占原来的位置；两个应用争同一项时后装的算数；停用后原来的回来', () async {
    final l10n = lookupL10n(const Locale('zh'));
    final entries = c.read(appEntriesProvider);
    const wanted = {'services.grades', 'today.tiles.schedule', 'tabs.card', 'today.tiles.payCode'};
    String service() => entries.feature('grades')!.label(l10n);
    _install([_app('a', replaces: wanted)]);
    expect([for (final f in entries.features) f.id], [for (final f in builtinFeatures) f.id, 'app:a']);
    expect(service(), '应用 a');
    expect(entries.feature('grades')!.group, FeatureGroup.study);
    final tile = entries.tile('schedule');
    expect((tile.label(l10n), tile.max), ('应用 a', builtinTile('schedule').max));
    expect(entries.tile('payCode').label(l10n), l10n.cardPayCode, reason: '不开放的不换');
    await pumpEventQueue();
    expect([for (final t in c.read(shellTabChoicesProvider)) t.id], ['timetable', 'card', 'news', 'app:a']);
    expect(c.read(shellTabChoicesProvider).named('card')!.app!.id, 'a');
    expect(c.read(shellTabsProvider), ['timetable', 'card'], reason: '用户排好的底栏不动');

    _install([_app('a', replaces: wanted), _app('b', replaces: {'services.grades'})]);
    expect(service(), '应用 b');
    expect(entries.tile('schedule').label(l10n), '应用 a', reason: '只有争的那一项换了');
    expect([for (final f in entries.mine) f.id], ['app:a', 'app:b']);

    await PluginSwitches.set('app:b', false);
    expect(service(), '应用 a');
    await PluginSwitches.set('app:a', false);
    expect(service(), l10n.gradesTitle);
    expect(entries.tile('schedule').label(l10n), l10n.tileSchedule);
    await PluginSwitches.forget('app:a');
    await PluginSwitches.forget('app:b');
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
