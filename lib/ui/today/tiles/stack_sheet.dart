import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/today_tiles.dart';
import '../../settings/settings_widgets.dart';
import 'smart_stack.dart';
import 'tile_settings_sheet.dart';
import 'tile_specs.dart';

/// 编辑时点一块叠放：列出各层，可以上移、移出成单独一块、移除；下面是这块叠放
/// 的两个开关（智能轮换、显示建议），有建议插进来时还能留下或不再建议。
///
/// 面板开着时布局照样在变（移走一层），所以按键去取当前那一块，不拿打开时的快照；
/// 只剩一层时就不再是叠放了，面板自己关掉。
class StackSheet extends ConsumerWidget {
  const StackSheet({super.key, required this.slotKey});

  final String slotKey;

  static Future<void> open(BuildContext context, String slotKey) =>
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        backgroundColor: context.colors.surface,
        builder: (_) => StackSheet(slotKey: slotKey),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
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
    final options = ref.read(stackOptionsProvider.notifier).of(slotKey);
    final suggested = missedUrgent(ref, l10n).byStack[slotKey] ?? const [];

    Widget action(String label, VoidCallback onTap) => TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 36),
            padding: const EdgeInsets.symmetric(horizontal: Gap.s),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text(label, style: t.action),
        );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.l, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: Gap.m),
              child: Text(l10n.tileStackTitle, style: t.heading),
            ),
            for (final (i, member) in slot.members.indexed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                child: Row(
                  children: [
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        color: c.surfaceMuted,
                        shape: rucShape(Radii.inner),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(7),
                        child: Icon(tileSpec(member).icon, size: 20, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: Gap.m),
                    Expanded(
                      child: Text(tileSpec(member).label(l10n),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                    ),
                    if (tileSpec(member).options.isNotEmpty)
                      action(l10n.tileSettings,
                          () => TileSettingsSheet.open(context, slotKey, member, slot.rect)),
                    if (i > 0) action(l10n.tileStackRaise, () => tiles.raise(slotKey, member)),
                    action(l10n.tileStackTakeOut, () {
                      final (w, h) = tileSpec(member).size;
                      tiles.takeOut(slotKey, member, w: w, h: h);
                    }),
                    action(l10n.tileRemove, () => tiles.remove(slotKey, member)),
                  ],
                ),
              ),
            // 智能叠放此刻插进来的建议：留下，或者以后不再建议它。
            if (suggested.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: Gap.l, bottom: Gap.xs),
                child: Text(l10n.tileSuggestionsNow, style: t.label),
              ),
              for (final spec in suggested)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                  child: Row(
                    children: [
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
            const SizedBox(height: Gap.m),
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
