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

/// 正在准备的几件事。等的时候又点了一次的不再做一遍，免得开出几页写信。
final _preparing = <String>{};

/// 准备草稿时可能要联网，没成就说原因。[key] 认出是同一件事；等得久了用 [waiting] 说在等什么。
Future<void> _prepare(
  BuildContext context,
  String key,
  Future<MailDraft> Function(ReplyDrafts drafts) make, {
  String? ask,
  String? waiting,
}) async {
  if (!_preparing.add(key)) return;
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void Function()? done;
  // 手机上就有的一下就好，提示条闪一下反而碍眼。
  final slow = waiting == null
      ? null
      : Timer(const Duration(milliseconds: 300), () {
          if (messenger.mounted) done = showMailWaiting(messenger, waiting);
        });
  try {
    final MailDraft draft;
    try {
      draft = await make(ProviderScope.containerOf(context, listen: false).read(replyDraftsProvider));
    } finally {
      _preparing.remove(key);
      slow?.cancel();
      done?.call();
    }
    if (context.mounted) await composeMail(context, draft, ask: ask);
  } on Object catch (error) {
    if (messenger.mounted) messenger.showRucSnackBar(l10n.mailChangeFailed(mailErrorText(l10n, error)), replace: true);
  }
}

/// 用提示条说正在等什么，返回的那个把它收走。中途被别的提示条换掉的，不会收错。
void Function() showMailWaiting(ScaffoldMessengerState messenger, String text) {
  var open = true;
  final bar = messenger.showRucSnackBarOf(Text(text), duration: const Duration(minutes: 5));
  unawaited(bar.closed.then((_) => open = false));
  return () {
    if (open && messenger.mounted) bar.close();
    open = false;
  };
}

Future<void> writeMail(BuildContext context, {String? account}) =>
    _prepare(context, 'new', (d) => d.compose(account: account));

Future<void> replyMail(BuildContext context, MailMessage mail, {bool all = false, String? ask}) =>
    _prepare(context, 're:${mail.summary.key}', (d) => d.of(mail, all: all), ask: ask);

Future<void> forwardMail(BuildContext context, MailMessage mail) => _prepare(
      context,
      'fwd:${mail.summary.key}',
      (d) async => d.forward(mail, await d.downloadAll(mail)),
      waiting: mail.attachments.isEmpty ? null : L10n.of(context).mailPreparing,
    );

Future<void> reopenDraft(BuildContext context, MailSummary mail) =>
    _prepare(context, 'draft:${mail.key}', (d) => d.reopen(mail), waiting: L10n.of(context).mailOpeningDraft);

/// 标已读、星标。没做成会变回来，说一声原因。
///
/// [tell] 给一次标很多封已读的：哪几封原来没读过，标完在列表上就看不出来了，说一声标了几封，
/// 能撤销，撤销只变回那几封。
Future<void> markMail(BuildContext context, List<MailSummary> mails, {bool? seen, bool? flagged, bool tell = false}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final box = ProviderScope.containerOf(context, listen: false).read(mailboxProvider.notifier);
  Future<void> mark(List<MailSummary> mails, {bool? seen, bool? flagged}) async {
    try {
      await box.mark(mails, seen: seen, flagged: flagged);
    } on MailFailure catch (failure) {
      if (messenger.mounted) messenger.showRucSnackBar(l10n.mailChangeFailed(mailFailureText(l10n, failure)), replace: true);
    }
  }

  final fresh = [if (tell && seen == true) for (final m in mails) if (!m.seen) m];
  final marking = mark(mails, seen: seen, flagged: flagged);
  if (fresh.isNotEmpty) {
    messenger.showRucSnackBar(
      l10n.mailMarkedRead(fresh.length),
      replace: true,
      action: SnackBarAction(
        label: l10n.actionUndo,
        onPressed: () => unawaited(mark([for (final m in fresh) m.copyWith(seen: true)], seen: false)),
      ),
    );
  }
  await marking;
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
