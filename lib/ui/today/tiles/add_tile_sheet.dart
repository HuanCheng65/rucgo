import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../design/motion.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/tile_grid.dart';
import 'tile_contents.dart';
import 'tile_preview.dart';
import 'tile_specs.dart';

/// 「添加磁贴」：所有磁贴按信息、功能、操作分组，每块都是它放到页面上的真实样子
/// （同样的格子、同样的默认大小、此刻的数据），点一块就加到最下面。
///
/// 每组里还没放的排在前面；已经在页面上的（包括叠在别的磁贴里的）排在后面、变淡、
/// 标「已添加」、点不了：同一块磁贴放两份只是重复，想换大小直接拖角。
///
/// 面板的底与「今天」页同一种底色，磁贴靠这一档色差浮起来，看到的就是放上去的样子。
class AddTileSheet extends StatelessWidget {
  const AddTileSheet({super.key, required this.placed, this.controller});

  final Set<String> placed;

  /// 面板拉高拉低时的滚动。
  final ScrollController? controller;

  /// 选中的磁贴；关掉面板就是 null。
  static Future<TileSpec?> open(BuildContext context, Set<String> placed) =>
      showModalBottomSheet<TileSpec>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        backgroundColor: context.colors.background,
        builder: (_) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.86,
          minChildSize: 0.5,
          maxChildSize: 1,
          builder: (context, controller) =>
              AddTileSheet(placed: placed, controller: controller),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    // 缩小摆开：六列的格子铺满面板的宽，正好等于页面上四列那么宽。磁贴按真实
    // 的格数占位，四格宽的占六列里的四列，两格的一行能放三块。
    final cell = TilePreview.cellOf(context);
    final full = 4 * cell + 3 * tileGap;
    final scale = full / (_columns * cell + (_columns - 1) * tileGap);
    final step = (cell + tileGap) * scale;

    Widget group(TileKind kind) {
      final fresh = [for (final s in tileSpecs) if (s.kind == kind && !placed.contains(s.id)) s];
      final added = [for (final s in tileSpecs) if (s.kind == kind && placed.contains(s.id)) s];
      // 按网格的规则摆：每块找最上、最左放得下的空当。已添加的接在后面，不插进
      // 前面留下的空当里，免得混在没放的中间。
      final rects = <GridRect>[];
      for (final s in fresh) {
        final (w, h) = s.size;
        rects.add(_fit(rects, s.id, w, h));
      }
      final freshRows = gridHeight(rects);
      for (final s in added) {
        final (w, h) = s.size;
        rects.add(_fit(rects, s.id, w, h, fromY: freshRows));
      }
      final rows = gridHeight(rects);
      final specs = {for (final s in [...fresh, ...added]) s.id: s};

      return Padding(
        padding: const EdgeInsets.only(bottom: Gap.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.m),
              child: Text(switch (kind) {
                TileKind.info => l10n.tileKindInfo,
                TileKind.feature => l10n.tileKindFeature,
                TileKind.action => l10n.tileKindAction,
              }, style: t.label),
            ),
            SizedBox(
              height: rows * step - tileGap * scale,
              child: Stack(
                children: [
                  for (final r in rects)
                    Positioned(
                      left: r.x * step,
                      top: r.y * step,
                      child: _Choice(
                        spec: specs[r.key]!,
                        scale: scale,
                        added: placed.contains(r.key),
                        onTap: () => Navigator.of(context).pop(specs[r.key]),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.xl),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.xl),
          child: Text(l10n.tileAdd, style: t.heading),
        ),
        for (final kind in TileKind.values) group(kind),
      ],
    );
  }
}

/// 面板里摆磁贴用几列，见 [AddTileSheet] 里的说明。
const _columns = 6;

/// 最上、最左放得下 [w]×[h] 的空当，从第 [fromY] 行找起。
GridRect _fit(List<GridRect> placed, String key, int w, int h, {int fromY = 0}) {
  for (var y = fromY;; y++) {
    for (var x = 0; x + w <= _columns; x++) {
      final spot = GridRect(key, x, y, w, h);
      if (!placed.any(spot.overlaps)) return spot;
    }
  }
}

/// 一块可选的磁贴：按下时略缩，松开就加。
class _Choice extends StatefulWidget {
  const _Choice({required this.spec, required this.scale, required this.added, required this.onTap});

  final TileSpec spec;
  final double scale;
  final bool added;
  final VoidCallback onTap;

  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  bool _down = false;

  void _press(bool down) {
    if (down != _down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final (w, h) = widget.spec.size;
    final preview = TilePreview(spec: widget.spec, w: w, h: h, scale: widget.scale);

    if (widget.added) {
      return Semantics(
        label: '${widget.spec.label(l10n)}，${l10n.tileAdded}',
        excludeSemantics: true,
        child: Stack(
          children: [
            Opacity(opacity: 0.4, child: preview),
            // 小磁贴缩下来只有一百来像素宽，放不下一行字，用一个勾标出来；读屏
            // 读的是上面那句「已添加」。
            Positioned(
              top: Gap.xs,
              right: Gap.xs,
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(color: c.textSecondary, shape: BoxShape.circle),
                child: Icon(Icons.check_rounded, size: 12, color: c.surface),
              ),
            ),
          ],
        ),
      );
    }

    return Semantics(
      button: true,
      label: widget.spec.label(l10n),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(true),
        onTapCancel: () => _press(false),
        onTapUp: (_) => _press(false),
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onTap();
        },
        child: AnimatedScale(
          scale: _down ? 0.96 : 1,
          duration: Motion.of(context, Motion.press),
          curve: Motion.pressCurve,
          child: preview,
        ),
      ),
    );
  }
}
