import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/mail.dart';
import '../settings/settings_widgets.dart';
import 'mail_account_page.dart';
import 'mail_connect_page.dart';
import 'mail_labels.dart';

/// 设置 › 邮箱的第一组：接进来的每个邮箱一行，最后一行添加。
class MailSettingsGroup extends ConsumerWidget {
  const MailSettingsGroup({super.key, this.first = false});

  final bool first;

  /// 选一家、填授权码，加一个邮箱。
  static Future<void> add(BuildContext context) async {
    final navigator = Navigator.of(context);
    final kind = await showRucSheet<MailKind>(context: context, builder: (_) => const _KindSheet());
    if (kind == null) return;
    await navigator.push(MaterialPageRoute<void>(builder: (_) => MailConnectPage(kind: kind)));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    return SettingsGroup(
      first: first,
      children: [
        for (final account in accounts)
          SettingsTile(
            leading: MailKindIcon(account.kind),
            title: mailAccountName(l10n, account),
            subtitle: account.address,
            value: account.expired ? l10n.mailExpired : null,
            valueColor: c.warning,
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => MailAccountPage(id: account.id))),
          ),
        SettingsTile(
          leading: accounts.isEmpty
              ? null
              : SettingsCategoryIcon(
                  color: c.surfaceMuted,
                  child: Icon(Icons.add_rounded, size: 20, color: c.textPrimary),
                ),
          title: l10n.mailAdd,
          onTap: () => add(context),
        ),
      ],
    );
  }
}

/// 选接哪一家的邮箱。
class _KindSheet extends StatelessWidget {
  const _KindSheet();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucSheetFrame(
      title: l10n.mailAdd,
      children: [
        RucSheetGroup(
          children: [
            for (final kind in MailKind.values)
              RucSheetOption(
                leading: MailKindIcon(kind),
                label: mailKindName(l10n, kind),
                onTap: () => Navigator.of(context).pop(kind),
              ),
          ],
        ),
      ],
    );
  }
}
