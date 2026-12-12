/// 记忆插件的界面：Remi 设置里「记忆」那一组（开关、记住的内容）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../ui/async_view.dart';
import '../../ui/settings/settings_widgets.dart';

/// 包在 Remi 设置的空插槽上：原来的东西（空的）后面接上「记忆」一组。
Widget memorySettings(BuildContext context, void _, Widget original) =>
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [original, const _MemoryGroup()]);

class _MemoryGroup extends ConsumerWidget {
  const _MemoryGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final config = ref.watch(assistantConfigProvider).value;
    if (config == null) return const SizedBox.shrink();
    final notifier = ref.read(assistantConfigProvider.notifier);
    final memories = ref.watch(memoryEntriesProvider);
    return SettingsGroup(
      label: l10n.assistantSettingsMemory,
      footer: l10n.assistantMemoryNote,
      children: [
        SettingsSwitchTile(
          title: l10n.assistantMemoryUse,
          value: config.memory,
          onChanged: (on) => notifier.save(AssistantConfig(provider: config.provider, llm: config.llm, memory: on)),
        ),
        SettingsTile(
          title: switch (memories) {
            AsyncData(:final value) => l10n.assistantMemoryList(value.length),
            _ => l10n.assistantMemoryListTitle,
          },
          searchKey: l10n.assistantMemoryListTitle,
          onTap: () => showRucSheet<void>(context: context, builder: (_) => const _MemorySheet()),
        ),
      ],
    );
  }
}

/// 记住的内容：一条一行，右侧红色「删除」，点了就删，不再确认（删的是一句偏好，
/// 用户再说一遍就又记上了）。底部说明这些只是参考。
class _MemorySheet extends ConsumerWidget {
  const _MemorySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final entries = ref.watch(memoryEntriesProvider);
    return RucSheetFrame(
      title: l10n.assistantMemoryListTitle,
      children: [
        RucAsync(
          value: entries,
          onRetry: () => ref.invalidate(memoryEntriesProvider),
          data: (list) => list.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xl),
                  child: Text(
                    l10n.assistantMemoryEmpty,
                    style: t.body.copyWith(color: c.textTertiary),
                    textAlign: TextAlign.center,
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, e) in list.indexed)
                      RucSheetGroupItem(
                        first: i == 0,
                        last: i == list.length - 1,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.xs, Gap.xs),
                          child: Row(
                            children: [
                              Expanded(child: Text(e.text, style: t.rowTitle)),
                              const SizedBox(width: Gap.s),
                              TextButton(
                                style: TextButton.styleFrom(foregroundColor: c.brand, shape: rucShape(Radii.inner)),
                                onPressed: () async {
                                  await ref.read(assistantMemoryProvider).delete(e.id);
                                  ref.invalidate(memoryEntriesProvider);
                                },
                                child: Text(l10n.assistantMemoryDelete),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.s, Gap.s),
          child: Text(l10n.assistantMemorySheetNote, style: t.rowMeta.copyWith(color: c.textTertiary)),
        ),
      ],
    );
  }
}
