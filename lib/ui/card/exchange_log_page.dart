import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/exchange_log.dart';
import '../async_view.dart';

/// 校园卡的收发记录：扫一扫、付款码被扫后的回包，拆壳后的明文。
///
/// 给排查用：这两处的回包要真用过一次才见得到，用户在这里一键复制发过来。
class ExchangeLogPage extends ConsumerWidget {
  const ExchangeLogPage({super.key});

  static const _pretty = JsonEncoder.withIndent('  ');

  static String _render(Exchange e) => _pretty.convert(e.toJson());

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final log = ref.watch(exchangeLogProvider);
    final rows = log.value ?? const <Exchange>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.exchangesTitle),
        actions: [
          IconButton(
            tooltip: l10n.exchangesCopy,
            icon: const Icon(Icons.copy_all),
            onPressed: rows.isEmpty
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(
                        ClipboardData(text: rows.map(_render).join('\n\n')));
                    messenger.showSnackBar(
                        SnackBar(content: Text(l10n.exchangesCopied)));
                  },
          ),
          IconButton(
            tooltip: l10n.exchangesClear,
            icon: const Icon(Icons.delete_outline),
            onPressed: rows.isEmpty
                ? null
                : () async {
                    await ref.read(smartcardRepositoryProvider).log.clear();
                    ref.invalidate(exchangeLogProvider);
                  },
          ),
        ],
      ),
      body: SafeArea(
        child: RucAsync(
          value: log,
          onRetry: () => ref.invalidate(exchangeLogProvider),
          data: (rows) => rows.isEmpty
              ? RucMessage(text: l10n.exchangesEmpty)
              : ListView.separated(
                  padding: const EdgeInsets.all(Gap.l),
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const Divider(height: Gap.xl),
                  itemBuilder: (_, i) => SelectableText(
                    _render(rows[i]),
                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                  ),
                ),
        ),
      ),
    );
  }
}
