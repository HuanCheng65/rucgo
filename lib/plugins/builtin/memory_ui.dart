/// 记忆插件的界面：Remi 设置里「记忆」那一组（开关、记住的内容）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/memory.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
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

/// 记住的内容：一条一行，右侧红色「删除」，点了就删，不确认；那一行留在原处写「已删除」，
/// 关掉面板之前都能撤销。底部说明这些只是参考。
class _MemorySheet extends StatefulWidget {
  const _MemorySheet(this.store);

  final MemoryStore store;

  @override
  State<_MemorySheet> createState() => _MemorySheetState();
}

class _MemorySheetState extends State<_MemorySheet> {
  /// 这次打开面板后删掉的，按编号。
  final _deleted = <String, MemoryEntry>{};

  Future<void> _delete(MemoryEntry entry) {
    setState(() => _deleted[entry.id] = entry);
    return widget.store.delete(entry.id);
  }

  Future<void> _undo(MemoryEntry entry) async {
    await widget.store.restore(entry);
    if (mounted) setState(() => _deleted.remove(entry.id));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return RucSheetFrame(
      title: l10n.assistantMemoryListTitle,
      children: [
        _Entries(
          widget.store,
          builder: (context, entries, retry) => RucAsync(
            value: entries,
            onRetry: retry,
            data: (kept) {
              // 与 [MemoryStore.all] 同一个次序，删掉的排在原来的位置。
              final list = {for (final e in kept) e.id: e, ..._deleted}.values.toList()
                ..sort((a, b) => b.updated.compareTo(a.updated));
              if (list.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xl),
                  child: Text(
                    l10n.assistantMemoryEmpty,
                    style: t.body.copyWith(color: c.textTertiary),
                    textAlign: TextAlign.center,
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, e) in list.indexed)
                    RucSheetGroupItem(
                      key: ValueKey(e.id),
                      first: i == 0,
                      last: i == list.length - 1,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.xs, Gap.xs),
                        child: Row(
                          children: [
                            Expanded(
                              child: RucSwitcher(
                                resize: true,
                                alignment: Alignment.centerLeft,
                                child: _deleted.containsKey(e.id)
                                    ? Text(
                                        l10n.assistantMemoryDeleted,
                                        key: const ValueKey('deleted'),
                                        style: t.rowTitle.copyWith(color: c.textTertiary),
                                      )
                                    : Text(e.text, key: const ValueKey('text'), style: t.rowTitle),
                              ),
                            ),
                            const SizedBox(width: Gap.s),
                            RucSwitcher(
                              fast: true,
                              alignment: Alignment.centerRight,
                              child: _deleted.containsKey(e.id)
                                  ? RucTextButton(
                                      key: const ValueKey('undo'),
                                      label: l10n.actionUndo,
                                      onPressed: () => _undo(e),
                                    )
                                  : RucTextButton(
                                      key: const ValueKey('delete'),
                                      label: l10n.assistantMemoryDelete,
                                      onPressed: () => _delete(e),
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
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
