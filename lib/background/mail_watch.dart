/// 新邮件：每 15 分钟看一次开了通知的邮箱、有迷你应用等着新邮件的邮箱，有新来的就通知、交给应用。
///
/// 15 分钟是 WorkManager 周期任务的下限，系统省电时还会更晚。学校与个人的邮件服务器不支持推送给
/// 第三方应用，要更及时只能一直连着，太费电。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../capabilities/campus/mail.dart' show mailEventData;
import '../capabilities/permissions.dart';
import '../events/event_log.dart';
import '../l10n/l10n.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../miniapp/permissions.dart';
import '../miniapp/user_apps.dart';
import '../plugins/switches.dart';
import '../reminders/notification_port.dart';
import '../reminders/reminder_plan.dart';
import '../state/mailbox.dart';

const mailWatchTask = 'mail-watch';

/// 有迷你应用在后台等新邮件的邮箱：用了 on('mail')、「邮件」设为始终允许、没有停用。
Set<String> mailboxesForApps(List<MailAccount> accounts) {
  final waiting = [
    for (final app in allMiniApps)
      if (app.events.contains(EventKinds.mail) &&
          PluginSwitches.isOn(app.caller) &&
          AppPermissions.grant(app.caller, AppPermission.mail.id)?.level == PermissionLevel.always)
        AppPermissions.closedMailboxes(app.caller),
  ];
  return {for (final a in accounts) if (waiting.any((closed) => !closed.contains(a.id))) a.id};
}

/// 有邮箱要看就登记，都不要就撤掉。
Future<void> scheduleMailWatch(MailPrefs prefs, List<MailAccount> accounts) =>
    accounts.any(prefs.notifies) || mailboxesForApps(accounts).isNotEmpty
    ? _register(ExistingPeriodicWorkPolicy.keep)
    : Workmanager().cancelByUniqueName(mailWatchTask);

/// 过 [wait] 再开始看。会撤掉正在跑的这一次，放在最后调。
Future<void> pauseMailWatch(Duration wait) => _register(ExistingPeriodicWorkPolicy.replace, wait);

Future<void> _register(ExistingPeriodicWorkPolicy policy, [Duration? wait]) => Workmanager().registerPeriodicTask(
  mailWatchTask,
  mailWatchTask,
  frequency: const Duration(minutes: 15),
  initialDelay: wait,
  constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
  existingWorkPolicy: policy,
);

/// 看一遍。[preferences] 里记着各邮箱看到了哪一封，只通知比它新的、未读的、不是订阅的。
///
/// [forApps] 里的邮箱，新来的（订阅、已读的也算）另外记进 [log]，记了新的就返回 true。[restored] 是用户从应用的
/// 整理里恢复回来的（Message-ID），编号是新的，邮件不是。
///
/// 第一次看只记下位置：刚接进来时不把以前的都通知一遍。
Future<bool> watchMail({
  required MailClient client,
  required List<MailAccount> accounts,
  required SharedPreferencesWithCache preferences,
  required NotificationPort port,
  required L10n l10n,
  EventLog? log,
  Set<String> forApps = const {},
  Set<String> restored = const {},
}) async {
  var arrived = false;
  final prefs = MailPrefs.decode(preferences.getString(MailboxKeys.prefs));
  final seen = switch (preferences.getString(MailboxKeys.notified)) {
    final text? => (jsonDecode(text) as Map<String, dynamic>).cast<String, int>(),
    null => <String, int>{},
  };
  final next = <String, int>{};
  for (final account in accounts) {
    final forApp = log != null && forApps.contains(account.id);
    if (!prefs.notifies(account) && !forApp) continue;
    final last = seen[account.id];
    try {
      final slice = await client.browse(account, MailFolder.inbox.path, limit: forApp ? 50 : 20);
      final top = slice.mails.fold(0, (max, m) => m.uid > max ? m.uid : max);
      next[account.id] = top;
      if (last == null) continue;
      final came = [
        for (final m in slice.mails)
          if (m.uid > last && !m.from.same(account.address) && !restored.contains(m.messageId)) m,
      ]..sort((a, b) => a.uid.compareTo(b.uid));
      if (forApp && came.isNotEmpty) {
        final events = await log.add(EventKinds.mail, news: true, [
          for (final m in came) (key: '${m.account}/${m.messageId ?? m.uid}', at: m.date, data: mailEventData(m, account)),
        ]);
        arrived = arrived || events.isNotEmpty;
      }
      if (!prefs.notifies(account)) continue;
      final fresh = [for (final m in came) if (!m.seen && !prefs.subscribed(m)) m];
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
  return arrived;
}

/// 邮件通知的编号从 0x40000000 起，别的通知都用不到这一段。
int _id(String key) {
  var h = 0;
  for (final u in key.codeUnits) {
    h = (h * 31 + u) & 0x3ffffff;
  }
  return 0x40000000 + h;
}
