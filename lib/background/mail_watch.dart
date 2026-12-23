/// 新邮件通知：每 15 分钟看一次开了通知的邮箱，有新来的就通知。
///
/// 15 分钟是 WorkManager 周期任务的下限，系统省电时还会更晚。学校与个人的邮件服务器不支持推送给
/// 第三方应用，要更及时只能一直连着，太费电。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../l10n/l10n.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../reminders/notification_port.dart';
import '../reminders/reminder_plan.dart';
import '../state/mailbox.dart';

const mailWatchTask = 'mail-watch';

/// 有邮箱要通知就登记，都不要就撤掉。
Future<void> scheduleMailWatch(MailPrefs prefs, List<MailAccount> accounts) => accounts.any(prefs.notifies)
    ? Workmanager().registerPeriodicTask(
        mailWatchTask,
        mailWatchTask,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      )
    : Workmanager().cancelByUniqueName(mailWatchTask);

/// 看一遍。[preferences] 里记着各邮箱看到了哪一封，只通知比它新的、未读的、不是订阅的。
///
/// 第一次看只记下位置：刚接进来时不把以前的都通知一遍。
Future<void> watchMail({
  required MailClient client,
  required List<MailAccount> accounts,
  required SharedPreferencesWithCache preferences,
  required NotificationPort port,
  required L10n l10n,
}) async {
  final prefs = MailPrefs.decode(preferences.getString(MailboxKeys.prefs));
  final seen = switch (preferences.getString(MailboxKeys.notified)) {
    final text? => (jsonDecode(text) as Map<String, dynamic>).cast<String, int>(),
    null => <String, int>{},
  };
  final next = <String, int>{};
  for (final account in accounts) {
    if (!prefs.notifies(account)) continue;
    final last = seen[account.id];
    try {
      final slice = await client.browse(account, MailFolder.inbox.path, limit: 20);
      final top = slice.mails.fold(0, (max, m) => m.uid > max ? m.uid : max);
      next[account.id] = top;
      if (last == null) continue;
      final fresh = [
        for (final m in slice.mails)
          if (m.uid > last && !m.seen && !prefs.subscribed(m) && !m.from.same(account.address)) m,
      ]..sort((a, b) => a.uid.compareTo(b.uid));
      if (fresh.length > 3) {
        await port.showMail(
          id: _id('${account.id}/new'),
          title: l10n.mailNewCount(fresh.length),
          body: [for (final m in fresh.reversed.take(5)) '${m.from.label}：${m.subject}'].join('\n'),
          target: const OpenMail(),
          l10n: l10n,
        );
      } else {
        for (final m in fresh) {
          await port.showMail(
            id: _id(m.key),
            title: m.from.label,
            body: [m.subject.isEmpty ? l10n.mailNoSubject : m.subject, if (m.preview.isNotEmpty) m.preview].join('\n'),
            target: OpenMail(jsonEncode(m.toJson())),
            l10n: l10n,
          );
        }
      }
    } on MailFailure {
      // 连不上、授权码失效：打开邮箱时页面上会说，这里不打扰，位置不动，下次接着看。
      if (last != null) next[account.id] = last;
    }
  }
  await preferences.setString(MailboxKeys.notified, jsonEncode(next));
}

/// 邮件通知的编号从 0x40000000 起，别的通知都用不到这一段。
int _id(String key) {
  var h = 0;
  for (final u in key.codeUnits) {
    h = (h * 31 + u) & 0x3ffffff;
  }
  return 0x40000000 + h;
}
