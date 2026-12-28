/// 「邮件」权限页里邮件特有的几块：可用的邮箱，应用整理过哪些邮件、把它们恢复回去。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../builder/app_look.dart' show MiniPillButton;
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_tidy.dart';
import '../../state/mail.dart';
import '../../state/mail_tidy.dart';
import '../../ui/mail/mail_labels.dart';
import '../../ui/settings/settings_widgets.dart';
import '../apps.dart';
import '../mail_undo.dart';
import '../permissions.dart';
import 'manage_parts.dart';

/// 应用 [caller] 整理过的，新的在前。已经移除的邮箱里的不列。
final mailTidiesProvider = FutureProvider.autoDispose.family<List<MailTidy>, String>((ref, caller) async {
  MailTidyStore.changes.addListener(ref.invalidateSelf);
  ref.onDispose(() => MailTidyStore.changes.removeListener(ref.invalidateSelf));
  final accounts = {for (final a in await ref.watch(mailAccountsProvider.future)) a.id};
  return [
    for (final t in await ref.watch(mailTidyStoreProvider).all(app: caller))
      if (t.withMails([for (final m in t.mails) if (accounts.contains(m.account)) m]) case final t when t.mails.isNotEmpty) t,
  ];
}, name: 'mailTidies');

/// 这个应用能用哪几个邮箱，读取与整理共用。
class MailboxChoices extends ConsumerWidget {
  const MailboxChoices({super.key, required this.app});

  final MiniAppManifest app;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(mailAccountsProvider).value ?? const [];
    final l10n = L10n.of(context);
    // 邮箱晚一步读好：展开，不把下面的一下子顶开。
    return RucMaybe(
      child: accounts.isEmpty
          ? null
          : SettingsGroup(
              label: '可用的邮箱',
              children: [
                for (final a in accounts)
                  SettingsSwitchTile(
                    title: mailAccountName(l10n, a),
                    subtitle: a.address,
                    value: !AppPermissions.closedMailboxes(app.caller).contains(a.id),
                    onChanged: (on) => unawaited(AppPermissions.setMailbox(app.caller, a.id, on)),
                  ),
              ],
            ),
    );
  }
}

/// 最近几次整理，点开看是哪几封。
class MailTidyRows extends ConsumerWidget {
  const MailTidyRows({super.key, required this.app, this.most});

  final MiniAppManifest app;

  /// 先列几次，更多的进另一页。
  final int? most;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(mailTidiesProvider(app.caller)).value ?? const <MailTidy>[];
    if (all.isEmpty) return const SizedBox.shrink();
    final shown = most == null ? all : all.take(most!).toList();
    return SettingsGroup(
      first: most == null,
      label: most == null ? null : '整理记录',
      children: [
        for (final t in shown)
          SettingsTile(
            title: mailTidyText(t),
            subtitle: '${dayName(t.at)} ${clockTime(t.at)}${t.background ? '，在后台' : ''}',
            value: t.left.isEmpty
                ? '已恢复'
                : t.left.length < t.mails.length
                ? '部分已恢复'
                : null,
            onTap: () => pushManage(context, MailTidyPage(app: app, id: t.id)),
          ),
        if (shown.length < all.length)
          SettingsTile(title: '全部记录', onTap: () => pushManage(context, MailTidyListPage(app: app))),
      ],
    );
  }
}

class MailTidyListPage extends StatelessWidget {
  const MailTidyListPage({super.key, required this.app});

  final MiniAppManifest app;

  @override
  Widget build(BuildContext context) => ManagePage(
    title: '整理记录',
    header: AppLine(app: app),
    builder: (context, _) => [MailTidyRows(app: app)],
  );
}

/// 一次整理：哪几封，恢复其中一封或全部。
class MailTidyPage extends ConsumerStatefulWidget {
  const MailTidyPage({super.key, required this.app, required this.id});

  final MiniAppManifest app;

  /// [MailTidy.id]。
  final String id;

  @override
  ConsumerState<MailTidyPage> createState() => _MailTidyPageState();
}

class _MailTidyPageState extends ConsumerState<MailTidyPage> {
  /// 正在恢复的。
  final _busy = <String>{};

  Future<void> _restore(MailTidy tidy, List<TidiedMail> all) async {
    // 「全部恢复」正在收起时又点到：已经在恢复的不再来一遍。
    final mails = [for (final m in all) if (!_busy.contains(m.key)) m];
    if (mails.isEmpty) return;
    final keys = {for (final m in mails) m.key};
    setState(() => _busy.addAll(keys));
    final messenger = ScaffoldMessenger.of(context);
    final problem = await restoreMails(
        ProviderScope.containerOf(context, listen: false), [(tidy, mails)], L10n.of(context));
    if (!mounted) return;
    setState(() => _busy.removeAll(keys));
    if (problem != null) messenger.showRucSnackBar(problem, replace: true);
  }

  @override
  Widget build(BuildContext context) {
    final tidy = ref.watch(mailTidiesProvider(widget.app.caller)).value?.where((t) => t.id == widget.id).firstOrNull;
    final l10n = L10n.of(context);
    final meta = context.type.rowMeta;
    return ManagePage(
      title: tidy == null ? '整理记录' : mailTidyText(tidy),
      header: AppLine(app: widget.app),
      builder: (context, _) {
        if (tidy == null) return const [];
        final waiting = [for (final m in tidy.left) if (!_busy.contains(m.key)) m];
        return [
          SettingsGroup(
            first: true,
            label: '${dayName(tidy.at)} ${clockTime(tidy.at)}${tidy.background ? '，在后台' : ''}',
            children: [
              for (final m in tidy.mails)
                SettingsTile(
                  title: m.title.isEmpty ? l10n.mailNoSubject : m.title,
                  subtitle: m.from,
                  // 恢复、正在恢复、已恢复在原处交替，钮换成字时行也跟着收。
                  trailing: RucResize(
                    fast: true,
                    alignment: Alignment.centerRight,
                    child: RucSwitcher(
                      fast: true,
                      alignment: Alignment.centerRight,
                      child: m.restored
                          ? Text('已恢复', key: const ValueKey('done'), style: meta)
                          : _busy.contains(m.key)
                          ? Text('正在恢复', key: const ValueKey('busy'), style: meta)
                          : MiniPillButton(label: '恢复', onTap: () => unawaited(_restore(tidy, [m]))),
                    ),
                  ),
                ),
            ],
          ),
          RucMaybe(
            child: tidy.mails.length > 1 && waiting.isNotEmpty
                ? SettingsGroup(
                    children: [SettingsTile(title: '全部恢复', trailing: const SizedBox.shrink(), onTap: () => unawaited(_restore(tidy, waiting)))],
                  )
                : null,
          ),
        ];
      },
    );
  }
}
