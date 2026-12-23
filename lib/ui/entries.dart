/// App 的入口：「今天」页的磁贴（[todayTiles]）与服务页的应用（[appFeatures]）两张列表。
/// 都是插件内核里的列表服务：App 自带的由 [BuiltinEntriesPlugin] 给，用户装的每个应用各由
/// 一个 [AppEntryPlugin] 给，读的地方（[AppEntries]）不分是谁给的。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/menu.dart';
import '../miniapp/manage/app_care.dart';
import '../miniapp/manage/app_page.dart';
import '../miniapp/manage/manage_parts.dart' show pushManage;
import '../miniapp/apps.dart';
import '../plugins/kernel.dart';
import '../state/plugins.dart';
import '../systems/portal/identity.dart';
import 'services/features.dart';
import 'today/tiles/tile_specs.dart';

/// App 自带的磁贴与应用。
class BuiltinEntriesPlugin extends Plugin {
  @override
  String get id => 'builtin.entries';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    scope
      ..contribute(todayTiles, (_) => builtinTiles)
      ..contribute(appFeatures, (_) => builtinFeatures);
  }
}

/// 一个迷你应用的磁贴与服务页入口。与它改 App 的那部分（MiniAppPlugin）分开装：停用改动、
/// 改动连着出错被停，都不影响从这里打开它。
class AppEntryPlugin extends Plugin {
  AppEntryPlugin(this.app, {this.on = true});

  final MiniAppManifest app;

  /// 启用着。停用的图标变淡，点了去管理页。
  final bool on;

  /// 排在 App 自带的后面。
  static const order = 100;

  @override
  String get id => 'entry:${app.caller}';

  @override
  Trust get trust => Trust.user;

  @override
  Grants get grants => Grants(provide: {todayTiles.name, appFeatures.name});

  @override
  void setup(PluginScope scope) {
    final tiles = [miniAppTile(app)];
    final features = [
      AppFeature(
        id: app.caller,
        group: FeatureGroup.mine,
        icon: app.icon,
        label: (_) => app.name,
        open: (context) => openMiniApp(context, app),
        pinnable: false,
        faded: !on,
        menu: (context) => [
          [
            RucMenuItem(
              icon: Icons.tune,
              label: '管理',
              onTap: () => pushManage(context, MiniAppManagePage(id: app.id)),
            ),
            RucMenuItem(
              icon: on ? Icons.pause_circle_outline : Icons.play_circle_outline,
              label: on ? '停用' : '启用',
              onTap: () => toggleMiniApp(context, app),
            ),
          ],
          if (app.userMade)
            [
              RucMenuItem(
                icon: Icons.delete_outline,
                label: '删除',
                destructive: true,
                onTap: () => unawaited(confirmDeleteMiniApp(context, app)),
              ),
            ],
        ],
      ),
    ];
    scope
      ..contribute(todayTiles, (_) => tiles, order: order)
      ..contribute(appFeatures, (_) => features, order: order);
  }
}

/// 读两张列表。列表变了 [appEntriesProvider] 换一个新的；手上这个也总是读到最新的，装、删
/// 应用后同一帧里找得到。
class AppEntries {
  AppEntries(this._kernel);

  final Kernel _kernel;

  (int, List<TileSpec>)? _tiles;
  (int, List<AppFeature>)? _features;

  /// 所有能放到「今天」页的磁贴。学校服务的快捷方式不列在里面，按编号用 [tile] 找。
  List<TileSpec> get tiles {
    final now = _kernel.revision(todayTiles);
    if (_tiles case (final at, final list) when at == now) return list;
    final list = _kernel.get(todayTiles, null);
    _tiles = (now, list);
    return list;
  }

  /// 服务页的所有应用，含用户自己的（[FeatureGroup.mine]）。
  List<AppFeature> get features {
    final now = _kernel.revision(appFeatures);
    if (_features case (final at, final list) when at == now) return list;
    final list = _kernel.get(appFeatures, null);
    _features = (now, list);
    return list;
  }

  /// 按名字找磁贴。存下来的布局里出现了没有的名字，说明存的东西坏了，直接报错。
  TileSpec tile(String id) =>
      serviceTile(id) ??
      tiles.where((s) => s.id == id).firstOrNull ??
      // 删应用时会把它的磁贴一起拿掉；万一布局里还留着（比如别处恢复的布局），
      // 画成一块不能点的占位，不让整页出错。
      (id.startsWith('app:') ? goneAppTile(id) : throw StateError('布局里有一块不认识的磁贴「$id」'));

  AppFeature? feature(String id) => features.where((f) => f.id == id).firstOrNull;

  /// 当前身份用得上的功能，不含用户自己的应用。身份还没取到时，只给人人都有的。
  List<AppFeature> featuresFor(StudyLevel? level) => [
        for (final f in features)
          if (f.listed && f.group != FeatureGroup.mine && f.availableTo(level)) f,
      ];

  /// 用户自己的应用。
  List<AppFeature> get mine => [for (final f in features) if (f.group == FeatureGroup.mine) f];

  /// 这块磁贴当前身份能不能放：对应的功能只给本科身份的（评教），别的身份不列。
  bool available(TileSpec spec, StudyLevel? level) => feature(spec.id)?.availableTo(level) ?? true;
}

final appEntriesProvider = Provider<AppEntries>((ref) {
  final kernel = ref.watch(pluginKernelProvider);
  // 只跟这两张列表：别的插件变了（应用存了数据、改了提示）不用重画整页磁贴。
  ref.watch(pluginGenerationProvider.select((_) => (kernel.revision(todayTiles), kernel.revision(appFeatures))));
  return AppEntries(kernel);
});
