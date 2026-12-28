/// 迷你应用在「今天」页上的磁贴：读存下来的那份、点了打开应用、按钮交给应用。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities/general/tile.dart';
import '../design/motion_kit.dart';
import '../plugins/switches.dart';
import '../state/capabilities.dart';
import '../ui/today/tiles/tile_contents.dart' show IconTile;
import '../ui/today/tiles/tile_surface.dart';
import 'apps.dart';
import 'background.dart';
import 'permissions.dart';
import 'tile_view.dart';

/// 一个应用存下来的磁贴。应用在这个进程里交了新的就重读；后台交的靠回到前台时重读
/// （外壳在回到前台时 invalidate）。
final miniAppTileProvider = FutureProvider.family<PublishedTile?, String>((ref, caller) {
  final sub = TileStore.changes.stream.where((c) => c == caller).listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return miniAppTileStore.read(caller);
});

class MiniAppTile extends ConsumerWidget {
  const MiniAppTile({super.key, required this.app, required this.extent});

  final MiniAppManifest app;
  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (kind, tile) = _tile(ref);
    // 停用、启用、头一次交出磁贴：原处交替。只是数变了不算，磁贴自己更新。
    return RucSwitcher(glass: true, child: KeyedSubtree(key: ValueKey(kind), child: tile));
  }

  (String, Widget) _tile(WidgetRef ref) {
    // 停用了：只留图标和名字，点了去管理页（见 [openMiniApp]）。
    if (!PluginSwitches.isOn(app.caller)) {
      return ('off', Opacity(opacity: 0.45, child: IconTile(extent: extent, icon: app.icon, label: app.name)));
    }
    // 磁贴摆在「今天」页上看着，也算在用。画完再记，画的时候不能惊动别的界面。
    WidgetsBinding.instance.addPostFrameCallback((_) => AppPermissions.touch(app.caller));
    final tree = ref.watch(miniAppTileProvider(app.caller)).value?.forSize(extent.w, extent.h);
    // 应用还没跑过、没交过这个大小的：画成快捷方式。
    if (tree == null) return ('icon', IconTile(extent: extent, icon: app.icon, label: app.name));
    return (
      'view',
      MiniAppTileView(
        extent: extent,
        tree: tree,
        onAction: (action) =>
            unawaited(MiniAppForeground.deliver(app, action, () => ref.read(capabilityRegistryProvider))),
      ),
    );
  }
}
