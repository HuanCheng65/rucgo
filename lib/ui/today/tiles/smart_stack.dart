/// 智能叠放的「建议」：页面上没放、又到了紧急的磁贴，临时插进一块叠放。
///
/// 照 iOS 的小组件建议：插在叠放最前面、标着「建议」，事情过了自动撤走；在叠放
/// 面板里可以「加入叠放」留下它，或者「不再建议」。插不进任何叠放的（没有开着建议
/// 的叠放、尺寸放不下），交给日期下面的「一览」说。同一件事只在一处出现。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/today_tiles.dart';
import 'tile_options.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 漏掉的紧急磁贴各去哪：插进哪块叠放，剩下哪些由一览来说。
class MissedUrgent {
  const MissedUrgent({required this.byStack, required this.glance});

  /// 叠放的键 → 插进去的磁贴，按 [tileSpecs] 的次序。
  final Map<String, List<TileSpec>> byStack;

  /// 没有叠放接得住的：磁贴与一览那一行写的话。
  final List<(TileSpec, String)> glance;
}

MissedUrgent missedUrgent(WidgetRef ref, L10n l10n) {
  final slots = ref.watch(todayTilesProvider);
  final options = ref.watch(stackOptionsProvider.notifier);
  ref.watch(stackOptionsProvider);
  final noSuggest = ref.watch(noSuggestProvider);
  final placed = {for (final s in slots) ...s.members};

  final missed = [
    for (final spec in tileSpecs)
      if (!spec.alwaysGlance &&
          !placed.contains(spec.id) &&
          spec.level?.call(ref, TileConfig.none) == TileLevel.urgent)
        if (spec.glance?.call(ref, l10n) case final text?) (spec, text),
  ];

  final stacks = [
    for (final s in slots)
      if (s.members.length > 1 && options.of(s.key).suggest) s,
  ];
  final byStack = <String, List<TileSpec>>{};
  // 一直要说的事不看放没放、紧不紧急，也不插进叠放，见 [TileSpec.alwaysGlance]。
  final glance = <(TileSpec, String)>[
    for (final spec in tileSpecs)
      if (spec.alwaysGlance)
        if (spec.glance?.call(ref, l10n) case final text?) (spec, text),
  ];
  for (final (spec, text) in missed) {
    // 插进第一块放得下它的叠放：叠放的大小不变，这一层得在它的上下限里。
    final limits = TileLimits.of([spec.id]);
    final stack = noSuggest.contains(spec.id)
        ? null
        : stacks.where((s) {
            final r = s.rect;
            return r.w >= limits.minW && r.w <= limits.maxW && r.h >= limits.minH && r.h <= limits.maxH;
          }).firstOrNull;
    if (stack == null) {
      glance.add((spec, text));
    } else {
      (byStack[stack.key] ??= []).add(spec);
    }
  }
  return MissedUrgent(byStack: byStack, glance: glance);
}
