import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/tile_grid.dart';
import '../../settings/settings_widgets.dart';
import 'tile_contents.dart';
import 'tile_options.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 编辑时点一块有设置的磁贴：上面是它此刻的样子，下面是它的选项，改了马上看到。
///
/// 改的是这一块（叠放里的这一层）自己的设置，见 [TileConfig]。
class TileSettingsSheet extends ConsumerWidget {
  const TileSettingsSheet({super.key, required this.slotKey, required this.member, required this.rect});

  final String slotKey;
  final String member;

  /// 这块在网格里的大小，预览按它画。
  final GridRect rect;

  static Future<void> open(BuildContext context, String slotKey, String member, GridRect rect) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: context.colors.surface,
        builder: (_) => TileSettingsSheet(slotKey: slotKey, member: member, rect: rect),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final spec = tileSpec(member);
    ref.watch(tileConfigProvider);
    final store = ref.read(tileConfigProvider.notifier);
    final config = store.of(slotKey, member);

    // 与网格同一种格子：四列，屏幕两边各留页面边距。
    final cell = (MediaQuery.sizeOf(context).width - 2 * pageInset - tileGap * 3) / 4;
    double span(int n) => n * cell + (n - 1) * tileGap;
    final level = spec.level?.call(ref, config) ?? TileLevel.calm;
    Widget preview = SizedBox(
      width: span(rect.w),
      height: span(rect.h),
      child: TileCell(
        size: cell,
        child: TileTap(
          onTap: null,
          child: TileSuggestion(
            suggested: false,
            child: TileLevelScope(
              level: level,
              child: TileConfigScope(config: config, child: spec.build(TileExtent(rect.w, rect.h))),
            ),
          ),
        ),
      ),
    );
    if (level == TileLevel.urgent) {
      final inverse = c.inverse;
      preview = Theme(
        data: Theme.of(context).copyWith(extensions: [inverse, RucTypography.of(inverse)]),
        child: preview,
      );
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: Gap.m),
              child: Text(spec.label(l10n), style: t.heading),
            ),
            DecoratedBox(
              decoration: ShapeDecoration(color: c.background, shape: rucShape(Radii.card + Gap.m)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: Gap.m),
                child: Center(child: IgnorePointer(child: preview)),
              ),
            ),
            const SizedBox(height: Gap.m),
            for (final option in spec.options)
              switch (option) {
                TileSwitch() => SettingsSwitchTile(
                    title: option.label(l10n),
                    subtitle: option.hint?.call(l10n),
                    value: config.flag(option),
                    onChanged: (v) => store.set(slotKey, member, option.id, v),
                  ),
                TileChoice() => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.l, Gap.xs, Gap.xs),
                        child: Text(option.label(l10n), style: t.label),
                      ),
                      if (option.hint case final hint?)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.xs),
                          child: Text(hint(l10n), style: t.rowMeta),
                        ),
                      for (final value in option.values)
                        SettingsChoiceTile(
                          title: option.describe(l10n, value),
                          selected: config.choice(option) == value,
                          onTap: () => store.set(slotKey, member, option.id, value),
                        ),
                    ],
                  ),
              },
          ],
        ),
      ),
    );
  }
}
