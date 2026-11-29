import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/menu.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/tile_grid.dart';
import '../../../state/today_tiles.dart';
import '../../settings/settings_widgets.dart';
import 'smart_stack.dart';
import 'tile_options.dart';
import 'tile_preview.dart';
import 'tile_settings_sheet.dart';
import 'tile_specs.dart';

/// 编辑时点一块叠放：一层一行，每行是这一层此刻的样子（真实内容，缩小）。
///
/// - **调顺序**：按住行尾的拖柄上下拖，或者长按整行拖。顺序就是左右滑的次序，
///   关了智能轮换时停在第一层。
/// - **设置、移出叠放、移除**：收在行尾的「⋯」里，低频的操作不摆在明面上。
///
/// 下面是这块叠放的两个开关（智能轮换、显示建议），有建议插进来时还能留下或不再建议。
///
/// 面板开着时布局照样在变（移走一层），所以按键去取当前那一块，不拿打开时的快照；
/// 只剩一层时就不再是叠放了，面板自己关掉。
class StackSheet extends ConsumerWidget {
  const StackSheet({super.key, required this.slotKey});

  final String slotKey;

  static Future<void> open(BuildContext context, String slotKey) =>
      showRucSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: context.colors.surface,
        builder: (_) => StackSheet(slotKey: slotKey),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final slot = ref.watch(todayTilesProvider).where((s) => s.key == slotKey).firstOrNull;
    if (slot == null || slot.members.length < 2) {
      // 移出一层是先删再加，布局连变两次，这里会连着建两次：只在面板还是最上面
      // 那一页时关，否则第二次会把底下的页面也关掉。
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && route != null && route.isCurrent) {
          Navigator.of(context).pop();
        }
      });
      return const SizedBox.shrink();
    }
    final tiles = ref.read(todayTilesProvider.notifier);
    ref.watch(stackOptionsProvider);
    ref.watch(tileConfigProvider);
    final configs = ref.read(tileConfigProvider.notifier);
    final options = ref.read(stackOptionsProvider.notifier).of(slotKey);
    final suggested = missedUrgent(ref, l10n).byStack[slotKey] ?? const [];

    Widget action(String label, VoidCallback onTap) => TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: Gap.s),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text(label, style: t.action),
        );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(l10n.tileStackTitle, style: t.heading),
                  const SizedBox(width: Gap.s),
                  Text(l10n.tileStackLayers(slot.members.length), style: t.rowMeta),
                ],
              ),
            ),
            AnimatedSize(
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              alignment: Alignment.topCenter,
              child: ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorderStart: (_) => HapticFeedback.selectionClick(),
                onReorderItem: (from, to) {
                  if (from == to) return;
                  HapticFeedback.selectionClick();
                  tiles.reorder(slotKey, from, to);
                },
                proxyDecorator: (child, _, animation) => AnimatedBuilder(
                  animation: animation,
                  builder: (context, child) {
                    final lift = Motion.enterCurve.transform(animation.value);
                    return Transform.scale(
                      scale: 1 + 0.02 * lift,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: rucShape(Radii.control),
                          shadows: [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, 0.16 * lift),
                              blurRadius: 18,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: child,
                      ),
                    );
                  },
                  child: child,
                ),
                children: [
                  for (final (i, member) in slot.members.indexed)
                    Padding(
                      key: ValueKey(member),
                      padding: const EdgeInsets.only(bottom: Gap.s),
                      child: ReorderableDelayedDragStartListener(
                        index: i,
                        child: _LayerRow(
                          spec: tileSpec(member),
                          rect: slot.rect,
                          config: configs.of(slotKey, member),
                          index: i,
                          onSettings: tileSpec(member).options.isEmpty
                              ? null
                              : () => TileSettingsSheet.open(context, slotKey, member, slot.rect),
                          onTakeOut: () {
                            final (w, h) = tileSpec(member).size;
                            tiles.takeOut(slotKey, member, w: w, h: h);
                          },
                          onRemove: () => tiles.remove(slotKey, member),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // 智能叠放此刻插进来的建议：留下，或者以后不再建议它。
            if (suggested.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, Gap.xs, Gap.xs),
                child: Text(l10n.tileSuggestionsNow, style: t.label),
              ),
              for (final spec in suggested)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                  child: Row(
                    children: [
                      _Thumb(spec: spec, rect: slot.rect, config: TileConfig.none),
                      const SizedBox(width: Gap.m),
                      Expanded(
                        child: Text(spec.label(l10n),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                      ),
                      action(l10n.tileSuggestKeep, () => tiles.addMember(slotKey, spec.id)),
                      action(l10n.tileSuggestNever,
                          () => ref.read(noSuggestProvider.notifier).add(spec.id)),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: Gap.s),
            SettingsSwitchTile(
              title: l10n.tileStackRotate,
              subtitle: l10n.tileStackRotateHint,
              value: options.rotate,
              onChanged: (v) => ref
                  .read(stackOptionsProvider.notifier)
                  .set(slotKey, options.copyWith(rotate: v)),
            ),
            SettingsSwitchTile(
              title: l10n.tileStackSuggest,
              subtitle: l10n.tileStackSuggestHint,
              value: options.suggest,
              onChanged: (v) => ref
                  .read(stackOptionsProvider.notifier)
                  .set(slotKey, options.copyWith(suggest: v)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 叠放里的一层：缩略的真实内容、名字、「⋯」、拖柄。
class _LayerRow extends StatelessWidget {
  const _LayerRow({
    required this.spec,
    required this.rect,
    required this.config,
    required this.index,
    required this.onSettings,
    required this.onTakeOut,
    required this.onRemove,
  });

  final TileSpec spec;
  final GridRect rect;
  final TileConfig config;
  final int index;
  final VoidCallback? onSettings;
  final VoidCallback onTakeOut;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return DecoratedBox(
      // 缩略图里的磁贴是表面色，压在比它深一档的底上才浮得起来，与「今天」页一样。
      decoration: ShapeDecoration(color: c.background, shape: rucShape(Radii.control)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, Gap.xs, Gap.s),
        child: Row(
          children: [
            _Thumb(spec: spec, rect: rect, config: config),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Text(spec.label(l10n),
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: t.rowTitle),
            ),
            RucMenu(
              semanticLabel: l10n.actionMore,
              groups: [
                [
                  if (onSettings case final VoidCallback onSettings)
                    RucMenuItem(
                      icon: Icons.tune_rounded,
                      label: l10n.tileSettings,
                      onTap: onSettings,
                    ),
                  RucMenuItem(
                    icon: Icons.move_up_rounded,
                    label: l10n.tileStackTakeOut,
                    onTap: onTakeOut,
                  ),
                ],
                [
                  RucMenuItem(
                    icon: Icons.delete_outline_rounded,
                    label: l10n.tileRemove,
                    destructive: true,
                    onTap: onRemove,
                  ),
                ],
              ],
              triggerBuilder: (context, toggle) => IconButton(
                tooltip: l10n.actionMore,
                onPressed: toggle,
                icon: Icon(Icons.more_horiz_rounded, color: c.textSecondary),
              ),
            ),
            ReorderableDragStartListener(
              index: index,
              child: Semantics(
                label: l10n.tileStackReorder,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(Icons.drag_handle_rounded, color: c.textTertiary),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一层的缩略图：按叠放的真实大小排好，缩到 [height] 高；太宽的（四格宽、一格高）
/// 按 [maxWidth] 再缩。
class _Thumb extends StatelessWidget {
  const _Thumb({required this.spec, required this.rect, required this.config});

  final TileSpec spec;
  final GridRect rect;
  final TileConfig config;

  static const height = 64.0;
  static const maxWidth = 112.0;

  @override
  Widget build(BuildContext context) {
    final w = TilePreview.spanOf(context, rect.w);
    final h = TilePreview.spanOf(context, rect.h);
    final scale = [height / h, maxWidth / w].reduce((a, b) => a < b ? a : b);
    return SizedBox(
      width: w * scale,
      height: height,
      child: Center(
        child: TilePreview(spec: spec, w: rect.w, h: rect.h, config: config, scale: scale),
      ),
    );
  }
}
