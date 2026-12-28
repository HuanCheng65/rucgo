import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../entries.dart';
import '../../../design/components.dart';
import '../../../design/menu.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/sheet.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/tile_grid.dart';
import '../../../state/today_tiles.dart';
import '../../settings/settings_widgets.dart';
import 'tile_options.dart';
import 'tile_preview.dart';
import 'tile_settings_sheet.dart';
import 'tile_specs.dart';

/// 编辑时点一块叠放：上面是这块叠放的开关（智能轮换），下面各层合成
/// 一块，一层一行，每行是这一层此刻的样子（真实内容，缩小）。
///
/// - **调顺序**：按住行尾的拖柄上下拖，或者长按整行拖。顺序就是左右滑的次序，
///   关了智能轮换时停在第一层。
/// - **设置、移出叠放、移除**：收在行尾的「⋯」里，低频的操作不摆在明面上。
///
/// 面板开着时布局照样在变（移走一层），所以按键去取当前那一块，不拿打开时的快照；
/// 只剩一层时就不再是叠放了，面板自己关掉。
class StackSheet extends ConsumerStatefulWidget {
  const StackSheet({super.key, required this.slotKey});

  final String slotKey;

  static Future<void> open(BuildContext context, String slotKey) =>
      showRucSheet<void>(
        context: context,
        builder: (_) => StackSheet(slotKey: slotKey),
      );

  @override
  ConsumerState<StackSheet> createState() => _StackSheetState();
}

/// 移除一块磁贴，提示条上能撤销。连同它自己的设置一起放回原处。
Future<void> removeTile(BuildContext context, WidgetRef ref, String slotKey, String member) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final name = ref.read(appEntriesProvider).tile(member).label(l10n);
  final undo = await ref.read(todayTilesProvider.notifier).remove(slotKey, member);
  _sayRemoved(messenger, l10n, name, undo);
}

void _sayRemoved(ScaffoldMessengerState messenger, L10n l10n, String name, Future<void> Function() undo) =>
    messenger.showRucSnackBar(
      l10n.tileRemoved(name),
      replace: true,
      action: SnackBarAction(label: l10n.actionUndo, onPressed: () => unawaited(undo())),
    );

class _StackSheetState extends ConsumerState<StackSheet> {
  String get slotKey => widget.slotKey;

  /// 刚移除的一层。提示条会被面板挡住，撤销写在面板里。
  ({String name, Future<void> Function() undo})? _removed;

  /// 正在收起的几层：先从原位收起，收完再真的移走。
  final _going = <String>{};

  /// 收起 [member] 那一行。移走以后只剩一层的不收：面板自己就关了。
  Future<void> _fold(String member, {required bool last}) async {
    if (last) return;
    final wait = Motion.of(context, Motion.exit);
    setState(() => _going.add(member));
    await Future<void>.delayed(wait);
  }

  Future<void> _takeOut(String member) async {
    if (_going.contains(member)) return;
    final tiles = ref.read(todayTilesProvider.notifier);
    final (w, h) = ref.read(appEntriesProvider).tile(member).size;
    await _fold(member, last: ref.read(todayTilesProvider).firstWhere((s) => s.key == slotKey).members.length <= 2);
    try {
      await tiles.takeOut(slotKey, member, w: w, h: h);
    } finally {
      if (mounted) setState(() => _going.remove(member));
    }
  }

  Future<void> _remove(String member) async {
    if (_going.contains(member)) return;
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final tiles = ref.read(todayTilesProvider.notifier);
    final name = ref.read(appEntriesProvider).tile(member).label(l10n);
    // 只剩一层时面板自己关掉，改由提示条说。
    final last = ref.read(todayTilesProvider).firstWhere((s) => s.key == slotKey).members.length <= 2;
    await _fold(member, last: last);
    final Future<void> Function() undo;
    try {
      undo = await tiles.remove(slotKey, member);
    } finally {
      if (mounted) setState(() => _going.remove(member));
    }
    if (last) {
      _sayRemoved(messenger, l10n, name, undo);
    } else if (mounted) {
      setState(() => _removed = (name: name, undo: undo));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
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

    Widget toggle(String label, String hint, bool value, StackOptions Function(bool) next) =>
        MergeSemantics(
          child: RucSheetOption(
            label: label,
            meta: hint,
            onTap: () => ref.read(stackOptionsProvider.notifier).set(slotKey, next(!value)),
            trailing: RucSwitch(
              value: value,
              onChanged: (v) => ref.read(stackOptionsProvider.notifier).set(slotKey, next(v)),
            ),
          ),
        );

    final members = slot.members;
    final entries = ref.watch(appEntriesProvider);
    return RucSheetFrame(
      title: l10n.tileStackTitle,
      children: [
        RucSheetGroup(children: [
          toggle(l10n.tileStackRotate, l10n.tileStackRotateHint, options.rotate,
              (v) => options.copyWith(rotate: v)),
        ]),
        // 各层合成一块，一层一行。
        Padding(
          padding: const EdgeInsets.only(bottom: Gap.m),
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
                        shape: rucShape(Radii.concentric(Radii.sheet, Gap.m)),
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
                for (final (i, member) in members.indexed)
                  ReorderableDelayedDragStartListener(
                    key: ValueKey(member),
                    index: i,
                    child: RucExpand(
                      open: !_going.contains(member),
                      builder: (context) => RucSheetGroupItem(
                        first: i == 0,
                        last: i == members.length - 1,
                        child: _LayerRow(
                          spec: entries.tile(member),
                          rect: slot.rect,
                          config: configs.of(slotKey, member),
                          index: i,
                          onSettings: entries.tile(member).options.isEmpty
                              ? null
                              : () => TileSettingsSheet.open(context, slotKey, member, slot.rect),
                          onTakeOut: () => unawaited(_takeOut(member)),
                          onRemove: () => unawaited(_remove(member)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ),
        RucMaybe(
          child: _removed == null ? null : Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, 0, Gap.s),
            child: Row(
              children: [
                Expanded(child: Text(l10n.tileRemoved(_removed?.name ?? ''), style: context.type.rowMeta)),
                RucTextButton(
                  label: l10n.actionUndo,
                  onPressed: () {
                    final undo = _removed?.undo;
                    setState(() => _removed = null);
                    if (undo != null) unawaited(undo());
                  },
                ),
              ],
            ),
          ),
        ),
      ],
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
    // 底色由外面的块给。缩略图里的磁贴是表面色，与块的浅灰底深浅两套都分得开。
    return Padding(
        padding: const EdgeInsets.fromLTRB(Gap.m, Gap.s, Gap.xs, Gap.s),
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
