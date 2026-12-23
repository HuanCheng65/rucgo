import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/menu.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import '../settings/settings_widgets.dart';
import 'mail_labels.dart';
import 'mail_settings.dart';
import 'mail_task_cards.dart' show setMailTasks;

/// 邮件设置。
class MailPrefsPage extends ConsumerStatefulWidget {
  const MailPrefsPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MailPrefsPage()));

  @override
  ConsumerState<MailPrefsPage> createState() => _MailPrefsPageState();
}

class _MailPrefsPageState extends ConsumerState<MailPrefsPage> {
  late final _signature = TextEditingController(text: ref.read(mailPrefsProvider).signature);

  @override
  void dispose() {
    _signature.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final prefs = ref.watch(mailPrefsProvider);
    final change = ref.read(mailPrefsProvider.notifier).change;
    final sender = accounts.where((a) => a.id == defaultSender(accounts, prefs)).firstOrNull;
    return Scaffold(
      body: RucPage(
        title: l10n.mailPrefs,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          SettingsGroup(
            first: true,
            children: [
              if (accounts.length > 1 && sender != null)
                RucMenu(
                  semanticLabel: l10n.mailDefaultSender,
                  groups: [
                    [
                      for (final a in accounts)
                        RucMenuItem(
                          label: mailAccountName(l10n, a),
                          selected: a.id == sender.id,
                          onTap: () => change((p) => p.copyWith(sender: a.id)),
                        ),
                    ],
                  ],
                  triggerBuilder: (context, toggle) => SettingsTile(
                    title: l10n.mailDefaultSender,
                    value: mailAccountName(l10n, sender),
                    popup: true,
                    onTap: toggle,
                  ),
                ),
              SettingsTile(
                title: l10n.mailManage,
                value: l10n.mailAccounts(accounts.length),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const _AccountsPage())),
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.mailNotify,
            children: [
              for (final a in accounts)
                SettingsSwitchTile(
                  title: mailAccountName(l10n, a),
                  value: prefs.notifies(a),
                  onChanged: (on) {
                    change((p) => p.copyWith(notify: {...p.notify, a.id: on}));
                    unawaited(ref.read(mailWatchSchedulerProvider)(ref.read(mailPrefsProvider), accounts));
                  },
                ),
            ],
          ),
          SettingsGroup(
            label: l10n.mailSignature,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                child: TextField(
                  controller: _signature,
                  minLines: 2,
                  maxLines: 6,
                  style: context.type.rowTitle,
                  onChanged: (text) => change((p) => p.copyWith(signature: text)),
                  decoration: InputDecoration.collapsed(
                    hintText: l10n.mailSignatureHint,
                    hintStyle: context.type.rowTitle.copyWith(color: context.colors.textTertiary),
                  ),
                ),
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.mailList,
            children: [
              SettingsSwitchTile(
                title: l10n.mailListTasks,
                value: prefs.todo ?? false,
                onChanged: (on) => unawaited(setMailTasks(context, ref, on)),
              ),
              SettingsSwitchTile(
                title: l10n.mailFold,
                value: prefs.fold,
                onChanged: (on) => change((p) => p.copyWith(fold: on)),
              ),
              SettingsSwitchTile(
                title: l10n.mailShowWaiting,
                value: prefs.waiting,
                onChanged: (on) => change((p) => p.copyWith(waiting: on)),
              ),
            ],
          ),
          const SizedBox(height: Gap.xl),
        ],
      ),
    );
  }
}

/// 接进来的邮箱，与外部工具页里那一组相同。
class _AccountsPage extends StatelessWidget {
  const _AccountsPage();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: RucPage(title: L10n.of(context).mailManage, children: const [MailSettingsGroup()]),
      );
}
