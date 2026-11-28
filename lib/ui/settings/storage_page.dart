import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/storage.dart';
import '../../systems/local_data.dart';
import '../async_view.dart';
import 'settings_widgets.dart';

/// 存储空间：一共占了多少、分几类各多少、一个「清理缓存」。
///
/// 照微信「存储空间」与 iOS「iPhone 储存空间」：先给总量与一条分色的条，再逐类
/// 列出，人能看出大头在哪。只给一个清理按钮——这几类都能再从学校系统取回来，
/// 分开清没有意义；登录状态与身份记录不在其中，清理后不用重新登录。
class StoragePage extends ConsumerWidget {
  const StoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final usage = ref.watch(localDataUsageMeasureProvider);

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucPageHeader(title: l10n.settingsStorage),
            RucAsync(
              value: usage,
              onRetry: () => ref.invalidate(localDataUsageMeasureProvider),
              data: (usage) {
                final total = usage.values.fold(0, (a, b) => a + b);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: pageInset + Gap.xs),
                      child: Text(formatBytes(total), style: t.figureL),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                          pageInset, Gap.m, pageInset, 0),
                      child: _UsageBar(usage: usage, total: total),
                    ),
                    SettingsGroup(
                      footer: l10n.storageFooter,
                      children: [
                        for (final kind in LocalDataKind.values)
                          SettingsTile(
                            title: _kindLabel(l10n, kind),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(formatBytes(usage[kind]!),
                                    style: t.rowMeta.copyWith(
                                        color: context.colors.textSecondary)),
                                const SizedBox(width: Gap.s),
                                _Swatch(color: _kindColor(context, kind)),
                              ],
                            ),
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                          pageInset, Gap.xxl, pageInset, 0),
                      child: RucButton(
                        label: l10n.storageClear,
                        primary: true,
                        onPressed: total == 0
                            ? null
                            : () => _clear(context, ref, total),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _clear(BuildContext context, WidgetRef ref, int total) async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.storageClearTitle, style: context.type.heading),
        content: Text(l10n.storageClearBody(formatBytes(total)),
            style: context.type.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.storageClearConfirm),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await clearLocalData(ref);
    messenger.showSnackBar(SnackBar(content: Text(l10n.storageCleared)));
  }
}

String _kindLabel(L10n l10n, LocalDataKind kind) => switch (kind) {
      LocalDataKind.photos => l10n.storagePhotos,
      LocalDataKind.attachments => l10n.storageAttachments,
      LocalDataKind.timetables => l10n.storageTimetables,
      LocalDataKind.exchangeLog => l10n.storageExchangeLog,
    };

Color _kindColor(BuildContext context, LocalDataKind kind) {
  final c = context.colors;
  return switch (kind) {
    LocalDataKind.photos => c.brand,
    LocalDataKind.attachments => c.warning,
    LocalDataKind.timetables => c.water,
    LocalDataKind.exchangeLog => c.textTertiary,
  };
}

/// 一条按各类占比分色的横条。
class _UsageBar extends StatelessWidget {
  const _UsageBar({required this.usage, required this.total});

  final Map<LocalDataKind, int> usage;
  final int total;

  @override
  Widget build(BuildContext context) {
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(Radii.mark),
      child: SizedBox(
        height: 10,
        child: total == 0
            ? ColoredBox(color: context.colors.surface)
            : Row(
                children: [
                  for (final kind in LocalDataKind.values)
                    if (usage[kind]! > 0)
                      Expanded(
                        // 至少给 1，太小的一类也看得见一道。
                        flex: (usage[kind]! * 1000 ~/ total).clamp(1, 1000),
                        child: ColoredBox(color: _kindColor(context, kind)),
                      ),
                ],
              ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 10,
        height: 10,
        decoration: ShapeDecoration(color: color, shape: rucShape(3)),
      );
}

/// 字节数写成「13.8 MB」这样。
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = unit == 0 || value >= 100
      ? value.round().toString()
      : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}
