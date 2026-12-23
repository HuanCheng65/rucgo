/// 收件箱、读信页、搜索页共用的动作：写、回复、转发，标记、移动、删除。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/mail_draft.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mailbox.dart';
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import '../failure.dart' show errorReason;
import 'mail_compose_page.dart';
import 'mail_labels.dart';
import 'mail_places.dart';
import 'mail_send.dart';

String mailErrorText(L10n l10n, Object error) => error is MailFailure ? mailFailureText(l10n, error) : errorReason(l10n, error);

/// 打开写信页写 [draft]，写完按了发送退回来，用提示条接着说；撤销就回到写信页。
///
/// 没发就离开的，草稿已经存下，说一声，可以删掉。[prepared] 是打开前已替用户写好的：没改就离开也要说。
Future<void> composeMail(BuildContext context, MailDraft draft, {String? ask, bool prepared = false}) => _compose(
      Navigator.of(context),
      ScaffoldMessenger.of(context),
      L10n.of(context),
      ProviderScope.containerOf(context, listen: false),
      draft,
      ask: ask,
      prepared: prepared,
    );

Future<void> _compose(
  NavigatorState navigator,
  ScaffoldMessengerState messenger,
  L10n l10n,
  ProviderContainer container,
  MailDraft draft, {
  String? ask,
  bool prepared = false,
}) async {
  if (draft.editable) {
    final revision = draft.revision;
    if (!await MailComposePage.openOn(navigator, draft, ask: ask)) {
      if ((draft.revision == revision && !prepared) || draft.untouched || !messenger.mounted) return;
      messenger.showRucSnackBar(
        l10n.mailDraftSaved,
        replace: true,
        action: SnackBarAction(
          label: l10n.mailDiscard,
          onPressed: () => unawaited(container.read(replyDraftsProvider).discard(draft)),
        ),
      );
      return;
    }
  }
  trackMailSending(messenger, l10n, draft, onUndo: () {
    if (navigator.mounted) unawaited(_compose(navigator, messenger, l10n, container, draft));
  });
}

/// 准备草稿时可能要联网，没成就说原因。
Future<void> _prepare(BuildContext context, Future<MailDraft> Function(ReplyDrafts drafts) make, {String? ask}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final draft = await make(ProviderScope.containerOf(context, listen: false).read(replyDraftsProvider));
    if (context.mounted) await composeMail(context, draft, ask: ask);
  } on Object catch (error) {
    messenger.showRucSnackBar(l10n.mailChangeFailed(mailErrorText(l10n, error)), replace: true);
  }
}

Future<void> writeMail(BuildContext context, {String? account}) => _prepare(context, (d) => d.compose(account: account));

Future<void> replyMail(BuildContext context, MailMessage mail, {bool all = false, String? ask}) =>
    _prepare(context, (d) => d.of(mail, all: all), ask: ask);

Future<void> forwardMail(BuildContext context, MailMessage mail) => _prepare(context, (d) async {
      if (mail.attachments.isEmpty) return d.forward(mail, const []);
      final messenger = ScaffoldMessenger.of(context);
      final waiting = messenger.showRucSnackBarOf(Text(L10n.of(context).mailPreparing), duration: const Duration(minutes: 5));
      try {
        return await d.forward(mail, await d.downloadAll(mail));
      } finally {
        waiting.close();
      }
    });

Future<void> reopenDraft(BuildContext context, MailSummary mail) => _prepare(context, (d) => d.reopen(mail));

/// 标已读、星标。没做成会变回来，说一声原因。
Future<void> markMail(BuildContext context, List<MailSummary> mails, {bool? seen, bool? flagged}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final box = ProviderScope.containerOf(context, listen: false).read(mailboxProvider.notifier);
  try {
    await box.mark(mails, seen: seen, flagged: flagged);
  } on MailFailure catch (failure) {
    messenger.showRucSnackBar(l10n.mailChangeFailed(mailFailureText(l10n, failure)), replace: true);
  }
}

/// 删除：移到「已删除」，几秒内可以撤销。已经在「已删除」或草稿里的先问一句，删了就没有了。
///
/// 结果为真是已经从列表里拿掉。
Future<bool> deleteMail(BuildContext context, List<MailSummary> mails) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final state = container.read(mailboxProvider);
  final gone = mails.any((m) {
    final trash = state.folder(m.account, MailRole.trash);
    return trash == null || trash.path == m.folder;
  });
  if (gone &&
      !await showRucConfirm(
        context,
        title: l10n.mailEraseTitle(mails.length),
        body: l10n.mailEraseBody,
        confirm: l10n.mailDelete,
        dismiss: l10n.mailCancel,
        destructive: true,
      )) {
    return false;
  }
  _leave(l10n, messenger, container, mails, l10n.mailDeleted(mails.length), role: MailRole.trash);
  return true;
}

Future<bool> moveMail(BuildContext context, List<MailSummary> mails, {MailRole? role}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  MailFolder? folder;
  if (role == null) {
    final from = {for (final m in mails) m.folder};
    folder = await pickMailFolder(context, [
      for (final f in container.read(mailboxProvider).foldersOf(mails.first.account))
        if (!(from.length == 1 && from.contains(f.path)) && f.role != MailRole.drafts && f.role != MailRole.sent) f,
    ]);
    if (folder == null) return false;
  }
  _leave(l10n, messenger, container, mails, l10n.mailMoved(mails.length), role: role, folder: folder);
  return true;
}

void _leave(
  L10n l10n,
  ScaffoldMessengerState messenger,
  ProviderContainer container,
  List<MailSummary> mails,
  String said, {
  MailRole? role,
  MailFolder? folder,
}) {
  final leave = container.read(mailboxProvider.notifier).leave(mails, role: role, folder: folder);
  final bar = messenger.showRucSnackBar(
    said,
    replace: true,
    action: SnackBarAction(label: l10n.mailUndo, onPressed: leave.undo),
  );
  // 提示条收走就不能反悔了，这时才动服务器上的。
  unawaited(bar.closed.then((_) async {
    try {
      await leave.commit();
    } on MailFailure catch (failure) {
      if (messenger.mounted) messenger.showRucSnackBar(l10n.mailChangeFailed(mailFailureText(l10n, failure)), replace: true);
    }
  }));
}

/// 移动只能在一个邮箱里做。
bool sameMailbox(Iterable<MailSummary> mails) => {for (final m in mails) m.account}.length == 1;

/// 一段往来里，当前文件夹的那几封。
List<MailSummary> mailsHere(Iterable<MailThread> threads) => [for (final t in threads) ...t.here];
