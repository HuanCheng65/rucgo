/// 记忆插件的界面：Remi 设置里「记忆」那一组（开关、记住的内容）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/memory.dart';
import '../../design/components.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../ui/async_view.dart';
import '../../ui/settings/settings_widgets.dart';
import 'memory_plugin.dart';

/// 包在 Remi 设置的空插槽上：原来的东西（空的）后面接上「记忆」一组。
Widget memorySettings(MemoryPlugin plugin, Widget original) =>
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [original, _MemoryGroup(plugin)]);

/// 全部记忆，改过就重新取。
class _Entries extends StatefulWidget {
  const _Entries(this.store, {required this.builder});

  final MemoryStore store;
  final Widget Function(BuildContext context, AsyncValue<List<MemoryEntry>> entries, VoidCallback retry) builder;

  @override
  State<_Entries> createState() => _EntriesState();
}

class _EntriesState extends State<_Entries> {
  AsyncValue<List<MemoryEntry>> _entries = const AsyncLoading();

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.store.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final entries = await AsyncValue.guard(widget.store.all);
    if (mounted) setState(() => _entries = entries);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _entries, _load);
}

class _MemoryGroup extends StatelessWidget {
  const _MemoryGroup(this.plugin);

  final MemoryPlugin plugin;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return ListenableBuilder(
      listenable: plugin,
      builder: (context, _) => switch (plugin.enabled) {
        null => const SizedBox.shrink(),
        final on => _Entries(
          plugin.store,
          builder: (context, entries, _) => SettingsGroup(
            label: l10n.assistantSettingsMemory,
            footer: l10n.assistantMemoryNote,
            children: [
              SettingsSwitchTile(title: l10n.assistantMemoryUse, value: on, onChanged: plugin.setEnabled),
              SettingsTile(
                title: switch (entries) {
                  AsyncData(:final value) => l10n.assistantMemoryList(value.length),
                  _ => l10n.assistantMemoryListTitle,
                },
                searchKey: l10n.assistantMemoryListTitle,
                onTap: () => showRucSheet<void>(context: context, builder: (_) => _MemorySheet(plugin.store)),
              ),
            ],
          ),
        ),
      },
    );
  }
}

/// 记住的内容：一条一行，右侧红色「删除」，点了就删，不再确认（删的是一句偏好，
/// 用户再说一遍就又记上了）。底部说明这些只是参考。
class _MemorySheet extends StatelessWidget {
  const _MemorySheet(this.store);

  final MemoryStore store;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return RucSheetFrame(
      title: l10n.assistantMemoryListTitle,
      children: [
        _Entries(
          store,
          builder: (context, entries, retry) => RucAsync(
            value: entries,
            onRetry: retry,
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
                                RucTextButton(label: l10n.assistantMemoryDelete, onPressed: () => store.delete(e.id)),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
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
