import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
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
      body: RucPage(
        title: l10n.exchangesTitle,
        actions: [
          RucBarAction(
            tooltip: l10n.exchangesCopy,
            icon: Icons.copy_all,
            onPressed: rows.isEmpty
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(
                        ClipboardData(text: rows.map(_render).join('\n\n')));
                    messenger.showRucSnackBar(l10n.exchangesCopied);
                  },
          ),
          RucBarAction(
            tooltip: l10n.exchangesClear,
            icon: Icons.delete_outline,
            onPressed: rows.isEmpty
                ? null
                : () async {
                    await ref.read(smartcardRepositoryProvider).log.clear();
                    ref.invalidate(exchangeLogProvider);
                  },
          ),
        ],
        padding: const EdgeInsets.all(Gap.l),
        children: [
          RucAsync(
            value: log,
            onRetry: () => ref.invalidate(exchangeLogProvider),
            data: (rows) => RucSwitcher(
              child: rows.isEmpty
                  ? RucMessage(text: l10n.exchangesEmpty)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (i, row) in rows.indexed) ...[
                          if (i > 0) const Divider(height: Gap.xl),
                          SelectableText(
                            _render(row),
                            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
