import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens.dart';
import 'tile_contents.dart';
import 'tile_options.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 网格之外的一块磁贴：添加磁贴、叠放面板、磁贴设置里看到的样子。
///
/// 内容与数据都是真的，按网格里同样的格子大小排好（四列，屏幕两边各留页面边距），
/// 再整体缩放到 [scale]。不接点按。
class TilePreview extends ConsumerWidget {
  const TilePreview({
    super.key,
    required this.spec,
    required this.w,
    required this.h,
    this.config = TileConfig.none,
    this.scale = 1,
    this.level,
  });

  final TileSpec spec;
  final int w;
  final int h;
  final TileConfig config;
  final double scale;

  /// 定死的轻重；不给就按此刻的数据算。磁贴库里一律是平常的样子。
  final TileLevel? level;

  /// 网格里一格的边长。
  static double cellOf(BuildContext context) =>
      (MediaQuery.sizeOf(context).width - 2 * pageInset - tileGap * 3) / 4;

  /// [cells] 格连同中间空隙的长度。
  static double spanOf(BuildContext context, int cells) =>
      cells * cellOf(context) + (cells - 1) * tileGap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cell = cellOf(context);
    final width = spanOf(context, w);
    final height = spanOf(context, h);
    final level = this.level ?? spec.level?.call(ref, config) ?? TileLevel.calm;
    Widget tile = SizedBox(
      width: width,
      height: height,
      child: TileCell(
        size: cell,
        child: TileTap(
          onTap: null,
          child: TileSuggestion(
            suggested: false,
            child: TileLevelScope(
              level: level,
              child: TileConfigScope(config: config, child: spec.build(TileExtent(w, h))),
            ),
          ),
        ),
      ),
    );
    if (level == TileLevel.urgent) {
      final inverse = context.colors.inverse;
      tile = Theme(
        data: Theme.of(context).copyWith(extensions: [inverse, RucTypography.of(inverse)]),
        child: tile,
      );
    }
    tile = IgnorePointer(child: RepaintBoundary(child: tile));
    if (scale == 1) return tile;
    return SizedBox(
      width: width * scale,
      height: height * scale,
      child: FittedBox(child: tile),
    );
  }
}
