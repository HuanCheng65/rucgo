import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart' show assistantChatProvider;
import '../../state/chat_history.dart' show chatStorageProvider;
import '../../state/storage.dart';
import '../../systems/local_data.dart';
import '../async_view.dart';
import 'settings_widgets.dart';

/// 存储空间：一共占了多少、分几类各多少、一个「清理缓存」。
///
/// 照微信「存储空间」与 iOS「iPhone 储存空间」：先给总量与一条分色的条，再逐类
/// 列出，人能看出大头在哪。底下一个清理按钮清全部——这几类都能再从学校系统取
/// 回来；登录状态与身份记录不在其中，清理后不用重新登录。离线数据还能单独清：
/// 点那一行。它是「今天」页先行显示的余额、成绩，有人只想清掉它而留着课表与照片。
class StoragePage extends ConsumerWidget {
  const StoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final usage = ref.watch(localDataUsageMeasureProvider);
    final chats = ref.watch(chatStorageProvider);

    return Scaffold(
      body: RucPage(
        title: l10n.settingsStorage,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: usage,
            onRetry: () => ref.invalidate(localDataUsageMeasureProvider),
            data: (usage) {
              final total = usage.values.fold(0, (a, b) => a + b);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: pageInset),
                    padding: const EdgeInsets.all(Gap.l),
                    decoration: ShapeDecoration(
                      color: context.colors.surface,
                      shape: rucShape(Radii.card),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(formatBytes(total), style: t.figureL),
                        const SizedBox(height: Gap.m),
                        _UsageBar(usage: usage, total: total),
                      ],
                    ),
                  ),
                  SettingsGroup(
                    footer: l10n.storageFooter,
                    children: [
                      for (final kind in LocalDataKind.values)
                        SettingsTile(
                          title: storageKindLabel(l10n, kind),
                          onTap: kind == LocalDataKind.offline && usage[kind]! > 0
                              ? () => _clearOffline(context, ref)
                              : null,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(formatBytes(usage[kind]!),
                                  style: t.rowMeta.copyWith(
                                      color: context.colors.textSecondary)),
                              const SizedBox(width: Gap.s),
                              _Swatch(color: _kindColor(context, kind)),
                              if (kind == LocalDataKind.offline && usage[kind]! > 0) ...[
                                const SizedBox(width: Gap.xs),
                                Icon(Icons.chevron_right_rounded,
                                    size: 18, color: context.colors.textTertiary),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        pageInset, Gap.l, pageInset, 0),
                    child: SettingsHighlight(
                      searchKey: l10n.storageClear,
                      child: RucButton(
                        label: l10n.storageClear,
                        primary: true,
                        onPressed: total == 0
                            ? null
                            : () => _clear(context, ref, total),
                      ),
                    ),
                  ),
                  // 对话记录取不回来，不算缓存：单独一组，单独删。
                  if (chats case AsyncData(value: final size)) ...[
                    SettingsGroup(
                      children: [
                        SettingsTile(
                          title: l10n.storageChats,
                          trailing: Text(formatBytes(size),
                              style: t.rowMeta.copyWith(
                                  color: context.colors.textSecondary)),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
                      child: SettingsHighlight(
                        searchKey: l10n.storageChatsDelete,
                        child: RucButton(
                          label: l10n.storageChatsDelete,
                          onPressed: size == 0
                              ? null
                              : () => _deleteChats(context, ref, size),
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _clearOffline(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    await clearOfflineData(ref);
    messenger.showRucSnackBar(l10n.storageOfflineCleared);
  }

  Future<void> _clear(BuildContext context, WidgetRef ref, int total) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.storageClearTitle,
      body: l10n.storageClearBody(formatBytes(total)),
      confirm: l10n.storageClearConfirm,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await clearLocalData(ref);
    messenger.showRucSnackBar(l10n.storageCleared);
  }
}

Future<void> _deleteChats(BuildContext context, WidgetRef ref, int size) async {
  final l10n = L10n.of(context);
  final ok = await showRucConfirm(
    context,
    title: l10n.storageChatsDelete,
    body: l10n.storageChatsDeleteBody(formatBytes(size)),
    confirm: l10n.chatDelete,
    dismiss: l10n.actionCancel,
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  await ref.read(assistantChatProvider.notifier).deleteAllChats();
  messenger.showRucSnackBar(l10n.storageChatsDeleted);
}

String storageKindLabel(L10n l10n, LocalDataKind kind) => switch (kind) {
      LocalDataKind.photos => l10n.storagePhotos,
      LocalDataKind.attachments => l10n.storageAttachments,
      LocalDataKind.timetables => l10n.storageTimetables,
      LocalDataKind.offline => l10n.storageOffline,
      LocalDataKind.finance => l10n.storageFinance,
      LocalDataKind.exchangeLog => l10n.storageExchangeLog,
    };

Color _kindColor(BuildContext context, LocalDataKind kind) {
  final c = context.colors;
  return switch (kind) {
    LocalDataKind.photos => c.brand,
    LocalDataKind.attachments => c.warning,
    LocalDataKind.timetables => c.water,
    LocalDataKind.offline => c.textPrimary,
    LocalDataKind.finance => c.positive,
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
            ? ColoredBox(color: context.colors.surfaceMuted)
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
        decoration: ShapeDecoration(color: color, shape: rucShape(Radii.mark)),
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
