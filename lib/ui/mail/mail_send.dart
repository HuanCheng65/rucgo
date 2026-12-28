import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../agent/mail_draft.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_client.dart';
import 'mail_labels.dart';

/// 从手机上选一个文件加进草稿。没有选为假。
Future<bool> attachMailFile(MailDraft draft) async {
  final file = await FilePicker.pickFile();
  final path = file?.path;
  if (file == null || path == null) return false;
  final size = await File(path).length();
  draft.attach(OutgoingFile(path: path, name: file.name, size: size));
  return true;
}

/// 用户按了发送：查一遍缺不缺东西，都齐了就开始倒数。开始了为真。
///
/// 草稿卡与写信页都走这里。发出只由这一处触发，Remi 碰不到。
Future<bool> sendMailDraft(BuildContext context, MailDraft draft) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  if (draft.to.isEmpty) {
    messenger.showRucSnackBar(l10n.mailNoRecipient, replace: true);
    return false;
  }
  if (draft.isEmpty && !draft.forward) {
    messenger.showRucSnackBar(l10n.mailEmptyBody, replace: true);
    return false;
  }
  if (draft.missesFile) {
    // 点了外面是空：什么也不做，留在原处。
    final attach = await Navigator.of(context, rootNavigator: true).push(rucConfirmRoute(
      context,
      title: l10n.mailNoFileTitle,
      body: l10n.mailNoFileBody,
      confirm: l10n.mailAttach,
      dismiss: l10n.mailSendAnyway,
    ));
    if (attach == null) return false;
    if (attach) {
      await attachMailFile(draft);
      return false;
    }
  }
  draft.send();
  return draft.state == MailDraftState.waiting;
}

/// 离开写信页以后，用提示条接着说这封邮件发到哪一步：倒数时可撤销，没发成时可接着编辑，都调
/// [onUndo] 回到写信页。
///
/// 只给没有草稿卡可看的地方（从邮件页点的回复）用。
void trackMailSending(ScaffoldMessengerState messenger, L10n l10n, MailDraft draft, {required VoidCallback onUndo}) {
  final waiting = messenger.showRucSnackBarOf(
    ListenableBuilder(
      listenable: draft,
      builder: (context, _) =>
          Text(draft.state == MailDraftState.waiting ? l10n.mailSendingIn(draft.remaining) : l10n.mailSending),
    ),
    // 由下面按状态收走，不到时自己走。
    duration: const Duration(minutes: 10),
    action: SnackBarAction(
      label: l10n.mailUndo,
      onPressed: () {
        if (draft.state != MailDraftState.waiting) return;
        draft.cancelSend();
        onUndo();
      },
    ),
  );
  late final VoidCallback watch;
  watch = () {
    switch (draft.state) {
      case MailDraftState.waiting || MailDraftState.sending:
        return;
      case MailDraftState.sent:
        waiting.close();
        messenger.showRucSnackBar(l10n.mailSent);
      case MailDraftState.editing:
        // 撤销时提示条自己收走；没发成的说一声原因，从这里就能回去改。
        if (draft.failure case final failure?) {
          waiting.close();
          messenger.showRucSnackBar(
            l10n.mailSendFailed(mailFailureText(l10n, failure)),
            action: SnackBarAction(label: l10n.mailEdit, onPressed: onUndo),
          );
        }
    }
    draft.removeListener(watch);
  };
  draft.addListener(watch);
}
