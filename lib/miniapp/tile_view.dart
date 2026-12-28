/// 迷你应用的磁贴画成「今天」页上的一块（2026-12-11 Echo 定的写法：tile(({w, h}) => …)）。
///
/// 树是应用跑完存下来的（见 capabilities/general/tile.dart），这里只画，不跑 JS。能用的
/// 组件是一个子集：Tile、Stack、Text（fit 缩字号）、Stat、List + Line、Chart、最多一个
/// Button。各组件自己按放得下的多少排：List 放几行算几行，放不下时最后一行换成应用给的
/// 「还有 N 件」。
library;

import 'package:flutter/material.dart';

import '../design/components.dart';
import '../design/tokens.dart';
import '../ui/today/tiles/tile_surface.dart';
import 'render.dart' show MiniValueText, miniColor, miniRole;
import 'canvas.dart' show MiniRing, miniRingParts, miniRingMax;
import 'time_text.dart';

/// 树的根上写的轻重。
TileLevel miniTileLevel(Map<String, Object?>? tree) => switch ((tree?['p'] as Map?)?['level']) {
      'attention' => TileLevel.attention,
      'urgent' => TileLevel.urgent,
      _ => TileLevel.calm,
    };

class MiniAppTileView extends StatelessWidget {
  const MiniAppTileView({super.key, required this.extent, required this.tree, required this.onAction});

  final TileExtent extent;
  final Map<String, Object?> tree;

  /// 磁贴上的按钮被点了：把编号交给应用。
  final void Function(String action) onAction;

  @override
  Widget build(BuildContext context) {
    // 与内置磁贴同一套留白（见 TileFrame）。
    final padding = extent.single
        ? const EdgeInsets.fromLTRB(Gap.m, Gap.m - 1, Gap.m, Gap.m - 1)
        : extent.w == 1
            ? const EdgeInsets.fromLTRB(Gap.m, Gap.l - 2, Gap.m, Gap.l - 2)
            : extent.h == 1
                ? const EdgeInsets.fromLTRB(Gap.l, Gap.m + 1, Gap.l, Gap.m + 1)
                : const EdgeInsets.fromLTRB(Gap.l + 2, Gap.l, Gap.l + 2, Gap.l);
    return TileSurface(
      padding: padding,
      // 字号放大等情况下还是放不下：裁掉。
      child: ClipRect(child: _Node(_N(tree), onAction, fill: true)),
    );
  }
}

/// 树上的一个节点。
class _N {
  _N(Map<String, Object?> m)
      : type = m['t'] as String? ?? '',
        props = (m['p'] as Map?)?.cast<String, Object?>() ?? const {},
        children = [for (final c in (m['c'] as List?) ?? const []) _N((c as Map).cast<String, Object?>())];

  final String type;
  final Map<String, Object?> props;
  final List<_N> children;

  String? str(String k) => switch (props[k]) {
        final String s => s,
        final num n => n == n.roundToDouble() ? '${n.round()}' : '$n',
        _ => null,
      };

  bool flag(String k) => props[k] == true;
  int? flex() => (props['flex'] as num?)?.toInt();
}

class _Node extends StatelessWidget {
  const _Node(this.n, this.onAction, {this.fill = false});

  final _N n;
  final void Function(String) onAction;

  /// 放满给的空间（根、Stat）。
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final level = TileLevelScope.maybeOf(context);
    Widget kids(Axis axis, {double gap = 0, CrossAxisAlignment? cross}) {
      final list = [
        for (final k in n.children)
          if (k.flex() case final f?)
            Expanded(flex: f, child: _Node(k, onAction, fill: true))
          // 竖排里 fit 的字高度不够时也跟着缩（一格高的磁贴放三行字）。
          else if (axis == Axis.vertical && k.type == 'Text' && k.flag('fit'))
            Flexible(child: _Node(k, onAction))
          else
            _Node(k, onAction),
      ];
      return Flex(
        direction: axis,
        spacing: gap,
        crossAxisAlignment: cross ?? (axis == Axis.vertical ? CrossAxisAlignment.stretch : CrossAxisAlignment.start),
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        children: list,
      );
    }

    switch (n.type) {
      case 'Tile':
        final label = n.str('label');
        final body = n.children.length == 1 ? _Node(n.children.single, onAction, fill: true) : kids(Axis.vertical);
        if (label == null) return body;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.rowMeta.copyWith(
                color: level == TileLevel.attention ? c.brand : c.textSecondary,
                fontWeight: level == TileLevel.attention ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            const SizedBox(height: Gap.xs),
            Expanded(child: body),
          ],
        );
      case 'Stack':
        return kids(n.str('dir') == 'row' ? Axis.horizontal : Axis.vertical, gap: _gap(n.str('gap')));
      case 'Text':
        var style = miniRole(t, n.str('role'));
        if (miniColor(c, n.str('tone')) case final color?) style = style.copyWith(color: color);
        // 注意：标签一类的小字（labelMedium）变成人大红，与内置磁贴的标签一样。
        if (level == TileLevel.attention && n.str('role') == 'labelMedium') {
          style = style.copyWith(color: c.brand, fontWeight: FontWeight.w700);
        }
        if (n.flag('numeric')) style = style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
        Widget line(String value) {
          final text = Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
          if (!n.flag('fit')) return text;
          return FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: text);
        }
        if (miniTime(n.props['time']) case final at?) {
          return MiniTimeText(at: at, format: n.str('format'), past: n.str('past'), builder: line);
        }
        return line(n.str('text') ?? '');
      case 'Stat':
        final unit = n.str('unit');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              n.str('label') ?? '',
              maxLines: 1,
              style: t.rowMeta.copyWith(
                color: level == TileLevel.attention ? c.brand : c.textSecondary,
                fontWeight: level == TileLevel.attention ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomLeft,
              child: MiniValueText(
                n.str('value') ?? '',
                style: t.figureL.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                suffix: unit == null ? null : ' $unit',
                suffixStyle: t.unit,
              ),
            ),
          ],
        );
      case 'List':
        return _List(n, onAction);
      case 'Line':
        return _Line(n);
      case 'Chart':
        return _Bars(n);
      case 'Ring':
        final parts = miniRingParts(n.props, c);
        return MiniRing(
          parts: parts,
          max: miniRingMax(n.props, parts),
          track: c.surfaceMuted,
          size: (n.props['size'] as num?)?.toDouble() ?? 56,
          animate: false,
          child: n.children.isEmpty ? null : _Node(n.children.first, onAction),
        );
      case 'Button':
        final action = n.str('action');
        return RucButton(
          label: n.children.isEmpty ? (n.str('label') ?? '') : (n.children.first.str('text') ?? ''),
          primary: n.flag('primary'),
          onPressed: action == null ? null : () => onAction(action),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

double _gap(String? g) => switch (g) {
      'xs' => Gap.xs,
      's' => Gap.s,
      'm' => Gap.m,
      'l' => Gap.l,
      'xl' => Gap.xl,
      _ => 0,
    };

/// 清单里一行的高度：名字一行、附注一行。
const _lineHeight = 40.0;

class _List extends StatelessWidget {
  const _List(this.n, this.onAction);

  final _N n;
  final void Function(String) onAction;

  @override
  Widget build(BuildContext context) {
    final more = (n.props['more'] as List?)?.cast<String>();
    return LayoutBuilder(builder: (context, box) {
      final fit = (box.maxHeight / _lineHeight).floor();
      final items = n.children;
      if (fit <= 0) return const SizedBox.shrink();
      final overflow = items.length > fit;
      final shown = overflow ? fit - 1 : items.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in items.take(shown)) SizedBox(height: _lineHeight, child: _Node(item, onAction)),
          if (overflow && more != null && shown < more.length)
            SizedBox(
              height: _lineHeight,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(more[shown], style: context.type.rowMeta.copyWith(color: context.colors.textSecondary)),
              ),
            ),
        ],
      );
    });
  }
}

class _Line extends StatelessWidget {
  const _Line(this.n);

  final _N n;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final meta = n.str('meta');
    final value = n.str('value');
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(n.str('title') ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(
                      color: c.textPrimary, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
              if (meta != null)
                Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta.copyWith(color: c.textSecondary)),
            ],
          ),
        ),
        if (value != null) Text(value, style: t.rowMeta.copyWith(color: c.textSecondary)),
      ],
    );
  }
}

/// 磁贴里的小柱状图：只有柱子，不画坐标。
class _Bars extends StatelessWidget {
  const _Bars(this.n);

  final _N n;

  @override
  Widget build(BuildContext context) {
    final data = [
      for (final d in (n.props['data'] as List?) ?? (((n.props['series'] as List?)?.firstOrNull as Map?)?['data'] as List?) ?? const [])
        if (d case {'value': final num v}) v.toDouble(),
    ];
    final height = (n.props['height'] as num?)?.toDouble() ?? 48;
    final top = data.fold(0.0, (a, b) => a > b ? a : b);
    final c = context.colors;
    return SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: 3,
        children: [
          for (final (i, v) in data.indexed)
            Expanded(
              child: FractionallySizedBox(
                heightFactor: top == 0 ? 0.05 : (v / top).clamp(0.05, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: i == data.length - 1 ? c.textPrimary : c.surfaceMuted,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
