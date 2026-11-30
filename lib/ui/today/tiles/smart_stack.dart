/// 一览替没放的磁贴说的事：页面上没放、又到了紧急的磁贴，加上整段时间都要记着
/// 的事（见 [TileSpec.alwaysGlance]）。同一件事只在一处出现。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/today_tiles.dart';
import 'tile_options.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 一览要说的：磁贴与那一行写的话。
List<(TileSpec, String)> missedUrgent(WidgetRef ref, L10n l10n) {
  final slots = ref.watch(todayTilesProvider);
  final placed = {for (final s in slots) ...s.members};
  return [
    for (final spec in tileSpecs)
      if (spec.alwaysGlance ||
          (!placed.contains(spec.id) && spec.level?.call(ref, TileConfig.none) == TileLevel.urgent))
        if (spec.glance?.call(ref, l10n) case final text?) (spec, text),
  ];
}
