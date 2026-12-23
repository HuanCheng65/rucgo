/// 迷你应用整理了邮件以后的撤销：用户正看着应用时，底部给一条提示；以后在它的「邮件」权限页里恢复。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities/capability.dart' show CapabilityCaller;
import '../design/motion_kit.dart';
import '../l10n/l10n.dart';
import '../mail/mail_client.dart' show MailFailure;
import '../mail/mail_tidy.dart';
import '../state/mail_tidy.dart';
import '../ui/mail/mail_labels.dart' show mailFailureText;
import 'apps.dart';
import 'hosts.dart';

/// 「已删除 3 封」。
String mailTidyText(MailTidy tidy, {int? count}) {
  final n = count ?? tidy.mails.length;
  return switch (tidy.kind) {
    MailTidyKind.trash => '已删除 $n 封',
    MailTidyKind.archive => '已归档 $n 封',
    MailTidyKind.move => '已将 $n 封移到「${tidy.place}」',
    MailTidyKind.mark => switch ((tidy.seen, tidy.flagged)) {
      (true, null) => '已将 $n 封标为已读',
      (false, null) => '已将 $n 封标为未读',
      (null, true) => '已为 $n 封加星标',
      (null, false) => '已取消 $n 封的星标',
      _ => '已修改 $n 封的标记',
    },
  };
}

/// 连着做的几次合成一条提示，一起撤销。
final _recent = <String, (DateTime, List<MailTidy>)>{};
const _together = Duration(seconds: 4);

void showMailTidied(CapabilityCaller caller, MailTidy tidy) {
  final app = miniAppByCaller(caller.id);
  final context = app == null ? null : MiniAppHosts.shownRoute(app.id)?.navigator?.context;
  if (context == null || !context.mounted) return;
  final now = DateTime.now();
  final all = [
    if (_recent[caller.id] case (final at, final before) when now.difference(at) < _together) ...before,
    tidy,
  ];
  _recent[caller.id] = (now, all);
  final same = all.every((t) => mailTidyText(t, count: 0) == mailTidyText(tidy, count: 0));
  final count = {for (final t in all) for (final m in t.mails) m.key}.length;
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final l10n = L10n.of(context);
  messenger.showRucSnackBar(
    same ? mailTidyText(tidy, count: count) : '已整理 $count 封',
    replace: true,
    action: SnackBarAction(
      label: l10n.mailUndo,
      onPressed: () {
        _recent.remove(caller.id);
        unawaited(() async {
          // 后做的先撤。
          final problem = await restoreMails(container, [for (final t in all.reversed) (t, null)], l10n);
          if (problem != null && messenger.mounted) messenger.showRucSnackBar(problem, replace: true);
        }());
      },
    ),
  );
}

/// 恢复几次整理（或其中几封），再叫应用重新读一遍。没有全部恢复时返回给用户看的原因。
Future<String?> restoreMails(ProviderContainer container, List<(MailTidy, List<TidiedMail>?)> wanted, L10n l10n) async {
  var missing = 0;
  try {
    for (final (tidy, mails) in wanted) {
      missing += (await container.read(mailTidierProvider).restore(tidy, mails: mails)).missing;
    }
  } on MailFailure catch (failure) {
    return '未能恢复：${mailFailureText(l10n, failure)}';
  } finally {
    for (final id in {for (final (tidy, _) in wanted) ?miniAppByCaller(tidy.app)?.id}) {
      MiniAppHosts.deliver(id, null);
    }
  }
  return missing == 0 ? null : '$missing 封未能恢复，可能已被移走或彻底删除';
}
