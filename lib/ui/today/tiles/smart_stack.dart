/// 一览替没放的磁贴说的事：页面上没放、又到了紧急的磁贴，加上整段时间都要记着
/// 的事（见 [TileSpec.alwaysGlance]）。同一件事只在一处出现。
///
/// 没放的磁贴不为一览去取数：只看手上已经有的（冷启动时的那一遍后台刷新、别的页面
/// 取到的），而且「过期的比没有更坏」的过期了就不算，见 [SourceLedger.inHand]。看的
/// 时候也只读不订阅：订阅了，一览就成了这些源的听众，过期以后回到页面时它们会因为
/// 一览而重取。数据变了一览照样知道，因为它 watch 着 [sourceLedgerProvider]。整段
/// 时间都要记着的事例外，照常去取。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/sources.dart';
import '../../../state/today_tiles.dart';
import 'tile_options.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 一览要说的：磁贴与那一行写的话。
List<(TileSpec, String)> missedUrgent(WidgetRef ref, L10n l10n) {
  final slots = ref.watch(todayTilesProvider);
  final placed = {for (final s in slots) ...s.members};
  // 手上的东西变了（取到了、失败了）就重新判断。
  ref.watch(sourceLedgerProvider);
  final ledger = ref.read(sourceLedgerProvider.notifier);
  bool inHand(TileSpec spec) => switch (spec.refresh) {
        final refresh? => ledger.inHand(refresh().shown.first),
        null => false,
      };
  final said = <(TileSpec, String)>[];
  for (final spec in tileSpecs) {
    final glance = spec.glance;
    if (glance == null) continue;
    final String? text;
    if (spec.alwaysGlance) {
      text = glance(ref.watch, l10n);
    } else if (!placed.contains(spec.id) &&
        inHand(spec) &&
        spec.level?.call(ref.read, TileConfig.none) == TileLevel.urgent) {
      text = glance(ref.read, l10n);
    } else {
      text = null;
    }
    if (text != null) said.add((spec, text));
  }
  return said;
}
