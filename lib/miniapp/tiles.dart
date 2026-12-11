/// 迷你应用在「今天」页上的磁贴：读存下来的那份、点了打开应用、按钮交给应用。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities/general/tile.dart';
import '../state/capabilities.dart';
import '../ui/today/tiles/tile_contents.dart' show IconTile;
import '../ui/today/tiles/tile_surface.dart';
import 'apps.dart';
import 'background.dart';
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
    final tree = ref.watch(miniAppTileProvider(app.caller)).value?.forSize(extent.w, extent.h);
    // 应用还没跑过、没交过这个大小的：画成快捷方式。
    if (tree == null) return IconTile(extent: extent, icon: app.icon, label: app.name);
    return MiniAppTileView(
      extent: extent,
      tree: tree,
      onAction: (action) =>
          unawaited(MiniAppForeground.deliver(app, action, () => ref.read(capabilityRegistryProvider))),
    );
  }
}
