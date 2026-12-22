import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../settings/settings_widgets.dart' show SettingsCategoryIcon;

/// 一家邮箱叫什么。
String mailKindName(L10n l10n, MailKind kind) => switch (kind) {
      MailKind.ruc => l10n.mailKindRuc,
      MailKind.qq => l10n.mailKindQq,
      MailKind.netease163 => l10n.mailKind163,
      MailKind.other => l10n.mailKindOther,
    };

/// 用户没起名时这个邮箱叫什么：其他邮箱用地址里的域名。
String mailDefaultName(L10n l10n, MailAccount account) =>
    account.kind == MailKind.other ? account.address.split('@').last : mailKindName(l10n, account.kind);

String mailAccountName(L10n l10n, MailAccount account) =>
    account.name.isEmpty ? mailDefaultName(l10n, account) : account.name;

String mailFolderName(L10n l10n, MailFolder folder) => folder.isInbox ? l10n.mailInbox : folder.name;

String mailRangeName(L10n l10n, MailRange range) => switch (range) {
      MailRange.month => l10n.mailRangeMonth,
      MailRange.quarter => l10n.mailRangeQuarter,
      MailRange.year => l10n.mailRangeYear,
      MailRange.all => l10n.mailRangeAll,
    };

/// 收发邮件没做成时给用户看的一句话。
String mailFailureText(L10n l10n, Object error) => switch (error) {
      MailAuthFailure() => l10n.mailExpired,
      MailUnreachable(:final host) => l10n.mailUnreachable(host),
      MailRefused(:final detail) => l10n.mailRefused(detail),
      _ => '$error',
    };

/// 一家邮箱的图标：设置里与名称排在一起，几个邮箱靠它分得快。
class MailKindIcon extends StatelessWidget {
  const MailKindIcon(this.kind, {super.key});

  final MailKind kind;

  @override
  Widget build(BuildContext context) {
    final (color, text) = switch (kind) {
      MailKind.ruc => (const Color(0xFF8C1D24), null),
      MailKind.qq => (const Color(0xFF2F6FDE), 'QQ'),
      MailKind.netease163 => (const Color(0xFFA9581B), '163'),
      MailKind.other => (const Color(0xFF6F6862), '@'),
    };
    return ExcludeSemantics(
      child: text == null
          ? SettingsCategoryIcon(color: color, icon: Icons.mail_outline_rounded)
          : SettingsCategoryIcon(
              color: color,
              child: Text(
                text,
                textScaler: TextScaler.noScaling,
                style: context.type.badge.copyWith(
                  fontFamily: 'Manrope',
                  fontSize: 13,
                  height: 1,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: Colors.white,
                ),
              ),
            ),
    );
  }
}
