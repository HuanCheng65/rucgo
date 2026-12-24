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
import '../../capabilities/permissions.dart' show AppPermission;
import '../../miniapp/manage/permission_pages.dart' show PermissionAppsPage;
import '../assistant/remi_mail_page.dart';
import '../settings/reminders_page.dart';
import '../settings/settings_widgets.dart';
import 'mail_labels.dart';
import 'mail_settings.dart';
import 'mail_task_cards.dart' show setMailTasks, setMailTranslate;

/// 设置 › 邮箱，也从邮箱页右上角的菜单进来：接进来的邮箱、默认发件邮箱、签名、列表。
///
/// 新邮件通知在设置 › 通知，Remi 能查看哪些在 Remi 的设置里，这一页只给去处。
class MailPrefsPage extends ConsumerStatefulWidget {
  const MailPrefsPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MailPrefsPage()));

  @override
  ConsumerState<MailPrefsPage> createState() => _MailPrefsPageState();
}

class _MailPrefsPageState extends ConsumerState<MailPrefsPage> {
  late final TextEditingController _signature;

  @override
  void initState() {
    super.initState();
    _signature = TextEditingController(text: ref.read(mailPrefsProvider).signature);
  }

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
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    return Scaffold(
      body: RucPage(
        title: l10n.mailGroup,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          const MailSettingsGroup(first: true),
          if (accounts.isNotEmpty) ...[
            if (accounts.length > 1 && sender != null)
              SettingsGroup(children: [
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
              ]),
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
            SettingsGroup(
              label: l10n.mailTranslate,
              footer: l10n.mailTranslateAutoNote,
              children: [
                SettingsSwitchTile(
                  title: l10n.mailTranslateAuto,
                  value: prefs.translate,
                  onChanged: (on) => unawaited(setMailTranslate(context, ref, on)),
                ),
              ],
            ),
            SettingsGroup(
              children: [
                SettingsTile(
                  title: l10n.mailNotify,
                  value: switch ([for (final a in accounts) if (prefs.notifies(a)) mailAccountName(l10n, a)]) {
                    [] => l10n.reminderNoneOn,
                    final names => names.join('、'),
                  },
                  // 开关和别的通知放在一起，这里只给取值与去处。
                  onTap: () => push(SettingsFocus(
                    target: mailAccountName(l10n, accounts.first),
                    child: const RemindersPage(),
                  )),
                ),
              ],
            ),
            SettingsGroup(
              label: l10n.mailViewers,
              children: [
                SettingsTile(
                  title: l10n.assistantName,
                  value: remiMailValue(l10n, accounts),
                  onTap: () => push(const RemiMailPage()),
                ),
                SettingsTile(
                  title: l10n.settingsMiniApps,
                  onTap: () => push(const PermissionAppsPage(permission: AppPermission.mail)),
                ),
              ],
            ),
          ],
          const SizedBox(height: Gap.xl),
        ],
      ),
    );
  }
}
