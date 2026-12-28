import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/mail.dart';
import '../assistant/assistant_model_page.dart' show SettingsInputRow;
import '../settings/settings_widgets.dart';
import 'mail_connect_page.dart';
import 'mail_labels.dart';

/// 一个邮箱的设置：名称、更新授权码、移除。Remi 能看到哪些在 Remi 的设置里（`remi_mail_page.dart`）。
class MailAccountPage extends ConsumerStatefulWidget {
  const MailAccountPage({super.key, required this.id});

  final String id;

  @override
  ConsumerState<MailAccountPage> createState() => _MailAccountPageState();
}

class _MailAccountPageState extends ConsumerState<MailAccountPage> {
  late final _notifier = ref.read(mailAccountsProvider.notifier);

  /// 移除之后、退出动画放完之前，页面照原样画着。
  late MailAccount _account =
      (ref.read(mailAccountsProvider).value ?? const []).firstWhere((a) => a.id == widget.id);
  late final _name = TextEditingController(text: _account.name);

  @override
  void initState() {
    super.initState();
    _notifier;
  }

  @override
  void dispose() {
    _saveName();
    _name.dispose();
    super.dispose();
  }

  void _saveName() {
    final name = _name.text.trim();
    if (name != _account.name) unawaited(_notifier.change(widget.id, (a) => a.copyWith(name: name)));
  }

  void _renew() => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => MailConnectPage(kind: _account.kind, account: _account)));

  Future<void> _remove() async {
    final l10n = L10n.of(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final yes = await showRucConfirm(
      context,
      title: l10n.mailRemove,
      body: l10n.mailRemoveBody,
      confirm: l10n.mailRemove,
      dismiss: l10n.mailCancel,
      destructive: true,
    );
    if (!yes) return;
    await _notifier.remove(widget.id);
    navigator.pop();
    messenger.showRucSnackBar(l10n.mailRemoved);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final account = _account = (ref.watch(mailAccountsProvider).value ?? const <MailAccount>[])
            .where((a) => a.id == widget.id)
            .firstOrNull ??
        _account;
    return Scaffold(
      body: RucPage(
        title: mailAccountName(l10n, account),
        header: Padding(
          padding: const EdgeInsets.only(bottom: Gap.l),
          child: Text(account.address, style: t.body.copyWith(color: c.textSecondary)),
        ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 换好授权码回来，这一条收走。
          RucExpand(
            open: account.expired,
            builder: (_) => SettingsBanner(
              icon: Icons.error_outline_rounded,
              title: l10n.mailExpired,
              body: l10n.mailExpiredBody,
              actionLabel: l10n.mailUpdateCode,
              onAction: _renew,
            ),
          ),
          SettingsGroup(
            first: true,
            children: [
              SettingsInputRow(
                label: l10n.mailNameLabel,
                controller: _name,
                freeText: true,
                maxLength: 20,
                hint: mailDefaultName(l10n, account),
                onChanged: () {},
                onDone: _saveName,
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsTile(title: l10n.mailUpdateCode, onTap: _renew),
              SettingsTile(title: l10n.mailRemove, destructive: true, onTap: _remove),
            ],
          ),
        ],
      ),
    );
  }
}
