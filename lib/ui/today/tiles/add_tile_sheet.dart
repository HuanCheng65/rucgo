import 'package:flutter/material.dart';

import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../card/card_format.dart';
import 'tile_specs.dart';

/// 「添加磁贴」：所有磁贴按信息、功能、操作分组摆开，点一个就加到最下面。
///
/// 已经在页面上的（包括叠在别的磁贴里的）变淡、点不了：同一块磁贴放两份只是
/// 重复，想换大小直接拖角。
class AddTileSheet extends StatelessWidget {
  const AddTileSheet({super.key, required this.placed});

  final Set<String> placed;

  /// 选中的磁贴；关掉面板就是 null。
  static Future<TileSpec?> open(BuildContext context, Set<String> placed) =>
      showModalBottomSheet<TileSpec>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: context.colors.surface,
        builder: (_) => AddTileSheet(placed: placed),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    Widget group(TileKind kind) {
      final specs = [for (final s in tileSpecs) if (s.kind == kind) s];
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
            GridView.count(
              crossAxisCount: 4,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: 0.95,
              children: [
                for (final spec in specs)
                  Opacity(
                    opacity: placed.contains(spec.id) ? 0.35 : 1,
                    child: IgnorePointer(
                      ignoring: placed.contains(spec.id),
                      child: RoundAction(
                        icon: spec.icon,
                        label: spec.label(l10n),
                        onTap: () => Navigator.of(context).pop(spec),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
        child: RoundActionBackground(
          color: c.surfaceMuted,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: Gap.xl),
                child: Text(l10n.tileAdd, style: t.heading),
              ),
              for (final kind in TileKind.values) group(kind),
            ],
          ),
        ),
      ),
    );
  }
}
