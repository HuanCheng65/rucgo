import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/tile_grid.dart';
import '../../../state/today_tiles.dart';
import 'tile_contents.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 「今天」页的磁贴网格：四列，格子是正方形，块与块之间隔 [tileGap]。
///
/// 位置与大小来自 [todayTilesProvider]。看的时候收起的磁贴（见 [TileSpec.hidden]）
/// 不占地方，其余的往上补齐；存下来的布局不因此改变，收起的那块回来时还在原处。
class TileBoard extends ConsumerWidget {
  const TileBoard({super.key, required this.nav});

  final TodayNav nav;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slots = ref.watch(todayTilesProvider);
    final shown = [
      for (final slot in slots)
        if (!(tileSpec(slot.members.first).hidden?.call(ref) ?? false)) slot,
    ];
    final rects = {
      for (final r in compact([for (final s in shown) s.rect])) r.key: r,
    };

    return LayoutBuilder(builder: (context, box) {
      final cell = (box.maxWidth - tileGap * (gridColumns - 1)) / gridColumns;
      double span(int cells) => cells * cell + (cells - 1) * tileGap;
      double offset(int cells) => cells * (cell + tileGap);
      final rows = gridHeight(rects.values);

      return SizedBox(
        height: rows == 0 ? 0 : span(rows),
        child: Stack(
          children: [
            for (final slot in shown)
              if (rects[slot.key] case final r?)
                Positioned(
                  key: ValueKey(slot.key),
                  left: offset(r.x),
                  top: offset(r.y),
                  width: span(r.w),
                  height: span(r.h),
                  child: _Tile(
                    spec: tileSpec(slot.members.first),
                    extent: TileExtent(r.w, r.h),
                    nav: nav,
                  ),
                ),
          ],
        ),
      );
    });
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.spec, required this.extent, required this.nav});

  final TileSpec spec;
  final TileExtent extent;
  final TodayNav nav;

  @override
  Widget build(BuildContext context) => TileTap(
        onTap: () => spec.open(context, nav),
        child: spec.build(extent),
      );
}
