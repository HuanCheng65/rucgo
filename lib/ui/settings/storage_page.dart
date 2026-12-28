import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../agent/chat_store.dart' show ChatSummary;
import '../../l10n/l10n.dart';
import '../../miniapp/manage/app_care.dart' show miniAppSizesProvider;
import '../../miniapp/manage/app_page.dart' show MiniAppManagePage;
import '../../state/assistant.dart' show assistantChatProvider, assistantClockProvider;
import '../../state/chat_history.dart' show chatListProvider, chatStorageProvider, startedOn;
import '../../state/conversations.dart' show conversationDaily;
import '../../state/plugins.dart' show pluginKernelProvider;
import '../../state/python.dart';
import '../../state/storage.dart';
import '../../systems/local_data.dart';
import '../assistant/python_page.dart';
import '../async_view.dart';
import '../format.dart' show formatDate;
import 'settings_widgets.dart';

/// 存储空间里的几项。
enum StoragePart { python, chats, cache, apps }

/// 各项占了多少字节。
final storagePartsProvider = FutureProvider.autoDispose<Map<StoragePart, int>>((ref) async {
  final python = ref.watch(pythonUsageProvider.future);
  final chats = ref.watch(chatStorageProvider.future);
  final cache = ref.watch(localDataUsageMeasureProvider.future);
  final apps = ref.watch(miniAppSizesProvider.future);
  return {
    StoragePart.python: (await python).total,
    StoragePart.chats: _sum((await chats).values),
    StoragePart.cache: _sum((await cache).values),
    StoragePart.apps: _sum((await apps).map((a) => a.bytes)),
  };
}, name: 'storageParts');

int _sum(Iterable<int> all) => all.fold(0, (a, b) => a + b);

/// 存储空间：一共占了多少、哪几项各多少，大的在前，点进去各自清理。
///
/// 「清理缓存」只删能重新获取的（[LocalDataKind]），登录状态与身份记录不在其中，清理后不用
/// 重新登录。对话、迷你应用、Python 在各自的页里删。
class StoragePage extends ConsumerWidget {
  const StoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Scaffold(
      body: RucPage(
        title: l10n.settingsStorage,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(storagePartsProvider),
            onRetry: () => ref
              ..invalidate(pythonUsageProvider)
              ..invalidate(chatStorageProvider)
              ..invalidate(localDataUsageMeasureProvider)
              ..invalidate(miniAppSizesProvider),
            data: (sizes) {
              final parts = StoragePart.values.where((p) => sizes[p]! > 0).toList()
                ..sort((a, b) => sizes[b]!.compareTo(sizes[a]!));
              Color color(StoragePart part) => switch (part) {
                    StoragePart.python => c.textPrimary,
                    StoragePart.chats => c.water,
                    StoragePart.cache => c.warning,
                    StoragePart.apps => c.textTertiary,
                  };
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  StorageCard(parts: [for (final p in parts) (bytes: sizes[p]!, color: color(p))]),
                  if (parts.isNotEmpty)
                    SettingsGroup(
                      children: [
                        for (final p in parts)
                          SettingsTile(
                            key: ValueKey(p),
                            leading: StorageSwatch(color: color(p)),
                            title: switch (p) {
                              StoragePart.python => l10n.pythonTitle,
                              StoragePart.chats => l10n.storageChats,
                              StoragePart.cache => l10n.storageCache,
                              StoragePart.apps => l10n.storageApps,
                            },
                            value: formatBytes(sizes[p]!),
                            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                              builder: (_) => switch (p) {
                                StoragePart.python => const PythonPage(),
                                StoragePart.chats => const ChatStoragePage(),
                                StoragePart.cache => const CachePage(),
                                StoragePart.apps => const AppStoragePage(),
                              },
                            )),
                          ),
                      ],
                    ),
                  _ClearCacheButton(size: sizes[StoragePart.cache]!),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 存储空间 › 缓存：分几类各多少。离线数据还能单独清：它是「今天」页先行显示的余额、成绩，
/// 有人只想清掉它而留着课表与照片。
class CachePage extends ConsumerWidget {
  const CachePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.storageCache,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(localDataUsageMeasureProvider),
            onRetry: () => ref.invalidate(localDataUsageMeasureProvider),
            data: (usage) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RucSwitcher(
                  resize: true,
                  child: _sum(usage.values) == 0
                      ? Padding(padding: const EdgeInsets.only(top: Gap.xxl), child: RucMessage(text: l10n.storageCacheEmpty))
                      : SettingsGroup(
                          first: true,
                          footer: usage[LocalDataKind.offline]! > 0 ? l10n.storageFooter : null,
                          children: [
                            for (final MapEntry(key: kind, value: bytes)
                                in usage.entries.where((e) => e.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value)))
                              StorageRow(key: ValueKey(kind), title: storageKindLabel(l10n, kind), bytes: bytes),
                            if (usage[LocalDataKind.offline]! > 0)
                              SettingsTile(
                                key: const ValueKey(#offlineClear),
                                title: l10n.storageOfflineClear,
                                destructive: true,
                                onTap: () => _clearOffline(context, ref),
                              ),
                          ],
                        ),
                ),
                _ClearCacheButton(size: _sum(usage.values)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _clearOffline(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.storageOfflineClear,
      body: l10n.storageOfflineClearBody,
      confirm: l10n.storageClearConfirm,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await clearOfflineData(ref);
    messenger.showRucSnackBar(l10n.storageOfflineCleared);
  }
}

class _ClearCacheButton extends ConsumerWidget {
  const _ClearCacheButton({required this.size});

  final int size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    // 没有可清的就不出现，清完了收起。
    return RucMaybe(
      child: size == 0
          ? null
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
              child: SettingsHighlight(
                searchKey: l10n.storageClear,
                child: RucButton(label: l10n.storageClear, primary: true, onPressed: () => _clear(context, ref)),
              ),
            ),
    );
  }

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.storageClearTitle,
      body: l10n.storageClearBody(formatBytes(size)),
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

/// 对话记录里的一行：一段对话，或连成一份的几段在 [day] 那天的。
typedef _ChatRow = ({List<String> ids, String title, DateTime? day, int bytes});

final _chatRowsProvider = FutureProvider.autoDispose<List<_ChatRow>>((ref) async {
  final sizes = ref.watch(chatStorageProvider.future);
  final chats = ref.watch(chatListProvider.future);
  final kernel = ref.watch(pluginKernelProvider);
  final all = await sizes;
  int size(Iterable<String> ids) => _sum(ids.map((id) => all[id] ?? 0));
  final daily = <ChatSummary>[];
  final rows = <_ChatRow>[];
  for (final chat in await chats) {
    if (kernel.get(conversationDaily, chat)) {
      daily.add(chat);
    } else {
      rows.add((ids: [chat.id], title: chat.title, day: null, bytes: size([chat.id])));
    }
  }
  for (final day in {for (final c in daily) DateUtils.dateOnly(c.started)}) {
    final ids = startedOn(day, daily);
    rows.add((ids: ids, title: '', day: day, bytes: size(ids)));
  }
  return rows..sort((a, b) => b.bytes.compareTo(a.bytes));
}, name: 'chatRows');

/// 存储空间 › 对话记录：每段对话连同其中的文件占多少，大的在前，点一段删一段。连成一份的几段
/// （[conversationDaily]）按天列，删也按天。
class ChatStoragePage extends ConsumerWidget {
  const ChatStoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final now = ref.watch(assistantClockProvider)();
    return Scaffold(
      body: RucPage(
        title: l10n.storageChats,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(_chatRowsProvider),
            onRetry: () => ref
              ..invalidate(chatStorageProvider)
              ..invalidate(chatListProvider),
            data: (rows) => RucSwitcher(
              child: rows.isEmpty
                ? Padding(padding: const EdgeInsets.only(top: Gap.xxl), child: RucMessage(text: l10n.storageChatsEmpty))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SettingsGroup(
                        first: true,
                        children: [
                          for (final row in rows)
                            StorageRow(
                              key: ValueKey(row.ids.join(' ')),
                              title: _title(l10n, row, now),
                              bytes: row.bytes,
                              onTap: () => _delete(
                                context,
                                title: row.day == null ? l10n.chatDeleteTitle : l10n.chatDeleteDay,
                                body: row.day == null
                                    ? l10n.storageChatDeleteBody(_short(row.title), formatBytes(row.bytes))
                                    : l10n.storageDayDeleteBody(_title(l10n, row, now), formatBytes(row.bytes)),
                                done: l10n.storageChatDeleted,
                                run: () async {
                                  final chat = ref.read(assistantChatProvider.notifier);
                                  for (final id in row.ids) {
                                    await chat.deleteChat(id);
                                  }
                                },
                              ),
                            ),
                        ],
                      ),
                      SettingsGroup(
                        children: [
                          SettingsTile(
                            title: l10n.storageChatsDelete,
                            destructive: true,
                            onTap: () => _delete(
                              context,
                              title: l10n.storageChatsDelete,
                              body: l10n.storageChatsDeleteBody(
                                  _sum(rows.map((r) => r.ids.length)), formatBytes(_sum(rows.map((r) => r.bytes)))),
                              done: l10n.storageChatsDeleted,
                              run: ref.read(assistantChatProvider.notifier).deleteAllChats,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
            ),
          ),
        ],
      ),
    );
  }

  static String _title(L10n l10n, _ChatRow row, DateTime now) =>
      row.day == null ? row.title : formatDate(l10n, row.day!, now: now);

  /// 没改过名的对话以第一问为名，可能很长。
  static String _short(String title) =>
      title.characters.length > 20 ? '${title.characters.take(20)}……' : title;

  Future<void> _delete(
    BuildContext context, {
    required String title,
    required String body,
    required String done,
    required Future<void> Function() run,
  }) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: title,
      body: body,
      confirm: l10n.chatDelete,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await run();
    messenger.showRucSnackBar(done);
  }
}

/// 存储空间 › 迷你应用：各占多少，点进应用自己的管理页删除。
class AppStoragePage extends ConsumerWidget {
  const AppStoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.storageApps,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(miniAppSizesProvider),
            onRetry: () => ref.invalidate(miniAppSizesProvider),
            data: (sizes) => SettingsGroup(
              first: true,
              children: [
                for (final (:app, :bytes) in sizes)
                  SettingsTile(
                    key: ValueKey(app.id),
                    title: app.name,
                    value: formatBytes(bytes),
                    onTap: () async {
                      await Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => MiniAppManagePage(id: app.id)));
                      // 可能在那一页里删掉了。
                      if (context.mounted) ref.invalidate(miniAppSizesProvider);
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 总量与一条按各项占比分色的横条，下面可以接图例。
class StorageCard extends StatelessWidget {
  const StorageCard({super.key, required this.parts, this.legend});

  final List<({int bytes, Color color})> parts;
  final Widget? legend;

  @override
  Widget build(BuildContext context) {
    final total = _sum(parts.map((p) => p.bytes));
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: context.colors.surface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RucNumberText(formatBytes(total), value: total, style: context.type.figureL),
          const SizedBox(height: Gap.m),
          StorageBar(parts: parts, total: total),
          if (legend case final legend?) ...[const SizedBox(height: Gap.m), legend],
        ],
      ),
    );
  }
}

/// 一条分色的横条，[parts] 加起来不到 [total] 的部分留空。各段变长变短时滑过去；段按颜色认，
/// 一条里不能有两段同色。
class StorageBar extends StatelessWidget {
  const StorageBar({super.key, required this.parts, required this.total});

  final List<({int bytes, Color color})> parts;
  final int total;

  @override
  Widget build(BuildContext context) {
    final rest = total - _sum(parts.map((p) => p.bytes));
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(Radii.mark),
      child: ColoredBox(
        color: context.colors.surfaceMuted,
        child: SizedBox(
          height: 10,
          child: Row(
            children: [
              // 至少给 1，太小的一项也看得见一道。
              for (final (:bytes, :color) in [...parts, (bytes: rest, color: Colors.transparent)])
                if (bytes > 0)
                  TweenAnimationBuilder<double>(
                    key: ValueKey(color),
                    tween: Tween(end: (bytes * 1000 / total).clamp(1, 1000)),
                    duration: Motion.of(context, Motion.enter),
                    curve: Motion.enterCurve,
                    builder: (context, share, part) => Expanded(flex: share.round(), child: part!),
                    child: SizedBox.expand(child: ColoredBox(color: color)),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class StorageSwatch extends StatelessWidget {
  const StorageSwatch({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 10,
        height: 10,
        decoration: ShapeDecoration(color: color, shape: rucShape(Radii.mark)),
      );
}

/// 名称与大小的一行，不带 ›。
class StorageRow extends StatelessWidget {
  const StorageRow({super.key, required this.title, required this.bytes, this.onTap});

  final String title;
  final int bytes;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => SettingsTile(
        title: title,
        onTap: onTap,
        trailing: Text(formatBytes(bytes), style: context.type.rowMeta.copyWith(color: context.colors.textSecondary)),
      );
}

String storageKindLabel(L10n l10n, LocalDataKind kind) => switch (kind) {
      LocalDataKind.photos => l10n.storagePhotos,
      LocalDataKind.attachments => l10n.storageAttachments,
      LocalDataKind.timetables => l10n.storageTimetables,
      LocalDataKind.offline => l10n.storageOffline,
      LocalDataKind.finance => l10n.storageFinance,
      LocalDataKind.exchangeLog => l10n.storageExchangeLog,
      LocalDataKind.mail => l10n.storageMail,
      LocalDataKind.courses => l10n.storageCourses,
      LocalDataKind.updates => l10n.storageUpdates,
      LocalDataKind.images => l10n.storageImages,
    };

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
