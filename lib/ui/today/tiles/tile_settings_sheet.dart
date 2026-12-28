import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../entries.dart';
import '../../../design/components.dart';
import '../../../design/motion_kit.dart';
import '../../../design/sheet.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/tile_grid.dart';
import '../../settings/settings_widgets.dart';
import '../../../state/today_tiles.dart';
import 'tile_options.dart';
import 'tile_preview.dart';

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
      showRucSheet<void>(
        context: context,
        builder: (_) => TileSettingsSheet(slotKey: slotKey, member: member, rect: rect),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final spec = ref.watch(appEntriesProvider).tile(member);
    ref.watch(tileConfigProvider);
    final store = ref.read(tileConfigProvider.notifier);
    final config = store.of(slotKey, member);

    final preview = TilePreview(spec: spec, w: rect.w, h: rect.h, config: config);

    return RucSheetFrame(
      title: spec.label(l10n),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.l),
          child: DecoratedBox(
            decoration: ShapeDecoration(color: c.background, shape: rucShape(Radii.card + Gap.m)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.m),
              child: Center(child: preview),
            ),
          ),
        ),
        for (final option in spec.options)
          switch (option) {
            TileSwitch() => RucSheetGroup(children: [
                MergeSemantics(
                  child: RucSheetOption(
                    label: option.label(l10n),
                    meta: option.hint?.call(l10n),
                    onTap: () => store.set(slotKey, member, option.id, !config.flag(option)),
                    trailing: RucSwitch(
                      value: config.flag(option),
                      onChanged: (v) => store.set(slotKey, member, option.id, v),
                    ),
                  ),
                ),
              ]),
            TileDynamicChoice() => _DynamicChoice(
                option: option,
                selected: config.pick(option),
                onPick: (value) => store.set(slotKey, member, option.id, value),
              ),
            TileChoice() => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RucSheetGroup(
                    label: option.label(l10n),
                    children: [
                      for (final value in option.values)
                        RucSheetOption(
                          label: option.describe(l10n, value),
                          selected: config.choice(option) == value,
                          onTap: () => store.set(slotKey, member, option.id, value),
                        ),
                    ],
                  ),
                  // 说明写在块下面，与系统设置一样：先看到选什么，再看到它管什么。
                  if (option.hint case final hint?)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
                      child: Text(hint(l10n), style: t.rowMeta),
                    ),
                ],
              ),
          },
      ],
    );
  }
}

/// 现查的单选，成一块：先「全部」那一项，再列查到的几项；查的时候与查不到时在块里
/// 直说。
class _DynamicChoice extends ConsumerWidget {
  const _DynamicChoice({required this.option, required this.selected, required this.onPick});

  final TileDynamicChoice option;
  final String selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final choices = option.choices(ref);
    return RucSheetGroup(
      label: option.label(l10n),
      children: [
        RucSheetOption(
          label: option.initialLabel(l10n),
          selected: selected == option.initial,
          onTap: () => onPick(option.initial),
        ),
        // 查到了，转圈与几项交替；变高由面板交代。
        RucSwitcher(child: switch (choices) {
          AsyncValue(value: final list?) => Column(
              key: const ValueKey('list'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, (id, name)) in list.indexed) ...[
                  if (i > 0) const Divider(),
                  RucSheetOption(label: name, selected: selected == id, onTap: () => onPick(id)),
                ],
              ],
            ),
          AsyncValue(hasError: true, isLoading: false) => ConstrainedBox(
                key: const ValueKey('failed'),
                constraints: const BoxConstraints(minHeight: RucSheetOption.height),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(l10n.tileOptChoicesFailed, style: t.rowMeta),
                  ),
                ),
              ),
          _ => const SizedBox(
                key: ValueKey('loading'),
                height: RucSheetOption.height,
                child: Center(child: RucSpinner(size: 20)),
              ),
        }),
      ],
    );
  }
}
