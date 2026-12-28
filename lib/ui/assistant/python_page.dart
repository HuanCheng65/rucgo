import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../python/python.dart';
import '../../state/python.dart';
import '../async_view.dart';
import '../settings/settings_widgets.dart';
import '../settings/storage_page.dart' show StorageBar, StorageCard, StorageRow, StorageSwatch, formatBytes;

/// Python 占了多少空间、装了哪些库，在这里清除；没下载时可以提前下载。从 Remi 设置和存储空间进。
///
/// 库只能一起清：它们互相依赖，单删一个会让别的用不了。
class PythonPage extends ConsumerStatefulWidget {
  const PythonPage({super.key});

  @override
  ConsumerState<PythonPage> createState() => _PythonPageState();
}

class _PythonPageState extends ConsumerState<PythonPage> {
  /// 先列几个库。
  static const _few = 3;

  late final _python = ref.read(pythonProvider);
  var _all = false;

  @override
  void initState() {
    super.initState();
    _python.downloading.addListener(_moved);
  }

  @override
  void dispose() {
    _python.downloading.removeListener(_moved);
    super.dispose();
  }

  /// 下载有进展。Remi 在对话里触发的也算。
  void _moved() {
    if (_python.downloading.value == null) ref.invalidate(pythonUsageProvider);
    setState(() {});
  }

  Future<void> _download() async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = L10n.of(context).pythonDownloadFailed;
    try {
      await _python.download();
    } on Object catch (error) {
      debugPrint('下载 Python 失败：$error');
      messenger.showRucSnackBar(failed);
    }
  }

  Future<void> _delete({
    required String title,
    required String body,
    required String confirm,
    required String done,
    required Future<bool> Function() run,
  }) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showRucConfirm(
      context,
      title: title,
      body: body,
      confirm: confirm,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok) return;
    final deleted = await run();
    if (mounted) ref.invalidate(pythonUsageProvider);
    messenger.showRucSnackBar(deleted ? done : l10n.pythonBusy);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.pythonTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 开始下载、下完、清掉：几种样子之间淡换。
          RucSwitcher(
            child: switch (_python.downloading.value) {
              final at? => Column(
                  key: const ValueKey('downloading'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _missing(l10n, _progress(l10n, at)),
                ),
              null => RucAsync(
                  value: ref.watch(pythonUsageProvider),
                  onRetry: () => ref.invalidate(pythonUsageProvider),
                  data: (usage) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: usage.total > 0
                        ? _downloaded(l10n, usage)
                        : _missing(
                            l10n,
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: pageInset),
                              child: RucButton(
                                label: l10n.pythonDownload,
                                detail: formatBytes(_python.bundle.size),
                                primary: true,
                                onPressed: _download,
                              ),
                            ),
                          ),
                  ),
                ),
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _missing(L10n l10n, Widget action) => [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset + Gap.xs, Gap.l),
          child: Text(l10n.pythonIntro, style: context.type.body),
        ),
        action,
      ];

  Widget _progress(L10n l10n, double at) {
    final c = context.colors;
    final size = _python.bundle.size, got = (size * at).round();
    final style = context.type.rowMeta.copyWith(color: c.textSecondary);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        spacing: Gap.m,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // 下完还要核对和解开，要几秒。
              Text(at < 1 ? l10n.pythonDownloading : l10n.pythonInstalling, style: style),
              if (at < 1) Text('${formatBytes(got)} / ${formatBytes(size)}', style: style),
            ],
          ),
          StorageBar(parts: [(bytes: got, color: c.textPrimary)], total: size),
        ],
      ),
    );
  }

  List<Widget> _downloaded(L10n l10n, PythonUsage usage) {
    final c = context.colors;
    final style = context.type.rowMeta.copyWith(color: c.textSecondary);
    Widget legend(String name, int bytes, Color color) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            StorageSwatch(color: color),
            const SizedBox(width: Gap.s),
            Text(name, style: style),
            const SizedBox(width: Gap.m),
            Text(formatBytes(bytes), style: style),
          ],
        );
    final libraries = usage.installed;
    final few = libraries.length <= _few + 1 ? libraries.length : _few;
    Widget row(({String name, int bytes}) library) => StorageRow(title: library.name, bytes: library.bytes);
    return [
      StorageCard(
        parts: [
          (bytes: usage.runtime, color: c.textPrimary),
          if (libraries.isNotEmpty) (bytes: usage.libraries, color: c.water),
        ],
        legend: Wrap(
          spacing: Gap.xl,
          runSpacing: Gap.xs,
          children: [
            legend(l10n.pythonRuntime(Python.version), usage.runtime, c.textPrimary),
            if (libraries.isNotEmpty) legend(l10n.pythonLibraries, usage.libraries, c.water),
          ],
        ),
      ),
      if (libraries.isNotEmpty)
        SettingsGroup(
          label: l10n.pythonLibraries,
          children: [
            // 点「全部显示」：其余的在原处展开。
            RucColumnChanges(
              children: [
                for (final library in libraries.take(_all ? libraries.length : few))
                  KeyedSubtree(key: ValueKey(library.name), child: row(library)),
                if (!_all && few < libraries.length)
                  SettingsTile(
                    key: const ValueKey(#all),
                    title: l10n.pythonShowAll(libraries.length),
                    trailing: const SizedBox.shrink(),
                    onTap: () => setState(() => _all = true),
                  ),
              ],
            ),
          ],
        ),
      SettingsGroup(
        children: [
          if (libraries.isNotEmpty)
            SettingsTile(
              title: l10n.pythonClear,
              destructive: true,
              onTap: () => _delete(
                title: l10n.pythonClear,
                body: l10n.pythonClearBody(libraries.length, formatBytes(usage.libraries)),
                confirm: l10n.pythonClearConfirm,
                done: l10n.pythonCleared,
                run: _python.clearLibraries,
              ),
            ),
          SettingsTile(
            title: l10n.pythonDelete,
            destructive: true,
            onTap: () => _delete(
              title: l10n.pythonDelete,
              body: (libraries.isEmpty ? l10n.pythonDeleteBody : l10n.pythonDeleteAllBody)(formatBytes(usage.total)),
              confirm: l10n.chatDelete,
              done: l10n.pythonDeleted,
              run: _python.remove,
            ),
          ),
        ],
      ),
    ];
  }
}
