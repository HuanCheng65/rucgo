/// 退出登录、换身份、清理缓存时各清掉什么。
///
/// 存在本机的每一样各登记一项，一项一个插件：以后新加了要存的东西，在存它的那边登记，不会漏清。应用自己存的
/// 数据不在这里，删应用时才清。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/builtin/item_plugin.dart';
import '../plugins/kernel.dart';
import '../widgets/widget_snapshot.dart';
import 'agenda_book.dart' show agendaStoreProvider;
import 'agents.dart' show agentMailProvider, agentRecordsProvider;
import 'assistant_config.dart' show secretStoreProvider;
import 'authorization.dart' show authLogProvider, forgetAuthorization;
import 'booking.dart' show BookingKeys;
import 'chat_history.dart' show chatStoreProvider;
import 'dependencies.dart';
import 'hall.dart' show hallDraftsKey;
import 'hall_history.dart';
import 'handin.dart' show handinStoreProvider;
import 'hospital.dart' show HospitalKeys;
import 'mail.dart' show forgetMail;
import 'mail_tidy.dart' show forgetAppMailProvider;
import 'mailbox.dart' show mailStoreProvider;
import 'obe.dart' show forgetObeAccounts;
import 'obe_book.dart' show obeStoreProvider;
import 'plugins.dart' show pluginStorageProvider;
import 'smartcard.dart' show LastFee;
import 'repair.dart' show RepairKeys;
import 'snapshots.dart';
import 'tasks.dart' show taskStoreProvider;
import 'usage_log.dart';
import 'visitor.dart' show visitorLastKey;

enum WipeAt {
  /// 「存储空间」里清理：能从学校系统再取回来的（`LocalDataKind`）。
  cache,

  /// 换成同一个人的另一个学号：上一个学号的都清，这个人自己的（记忆、对话、待办、邮箱）留着。
  switchIdentity,

  /// 退出登录：这个人的都清，连同 [cache] 的。
  signOut,
}

class LocalWipe {
  const LocalWipe(this.id, this.at, this.run);

  final String id;
  final Set<WipeAt> at;
  final Future<void> Function(ProviderContainer c) run;
}

String _id(LocalWipe wipe) => wipe.id;

const localWipes = ListMethod<void, LocalWipe>(
  'app.wipe@1',
  id: _id,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

List<Plugin> wipePlugins() => itemPlugins('app.wipe.', localWipes, builtinWipes);

/// 照登记的先后清 [at] 那一次该清的。
Future<void> wipeLocal(ProviderContainer c, Kernel kernel, WipeAt at) async {
  for (final wipe in kernel.get(localWipes, null)) {
    if (wipe.at.contains(at)) await wipe.run(c);
  }
}

const _cache = {WipeAt.cache, WipeAt.signOut};
const _cached = {WipeAt.cache, WipeAt.switchIdentity, WipeAt.signOut};
const _identity = {WipeAt.switchIdentity, WipeAt.signOut};
const _person = {WipeAt.signOut};

final builtinWipes = [
  LocalWipe('avatars', _cache, (c) => c.read(portalRepositoryProvider).forgetAvatars()),
  LocalWipe('photos', _cached, (c) => c.read(smartcardRepositoryProvider).forgetPhotos()),
  LocalWipe('downloads', _cache, (c) => c.read(downloadsProvider).clear()),
  // 打开过的邮件与课程附件、下载的安装包。
  LocalWipe('temporary', _cache, (c) => c.read(localDataUsageProvider).clearTemporary()),
  LocalWipe('graduate', _cached, (c) => c.read(graduateRepositoryProvider).clearCache()),
  LocalWipe('undergraduate', _cached, (c) => c.read(undergraduateRepositoryProvider).clearCache()),
  LocalWipe('portal', _cached, (c) => c.read(portalRepositoryProvider).clearCache()),
  LocalWipe('exchanges', _cache, (c) => c.read(smartcardRepositoryProvider).log.clear()),
  LocalWipe('finance', _cached, (c) => c.read(financeRepositoryProvider).forget()),
  // 盘上的余额、成绩。没有注入时是 null（测试里）。
  LocalWipe('snapshots', _cached, (c) async => c.read(snapshotStoreProvider)?.clear()),
  LocalWipe('account', _person, (c) => c.read(portalRepositoryProvider).forgetAccount()),
  // 上一个人的课、预约、活动的提醒不能在新身份下照响。
  LocalWipe('reminders', _identity, (c) => c.read(reminderSchedulerProvider).forgetIdentity()),
  // 系统日历里不能还留着上一个人的课与考试。开关留着，新身份登录后照常写。
  LocalWipe('calendar', _identity, (c) => c.read(calendarEngineProvider).removeCalendar()),
  // 桌面上不能还摆着上一个人的余额与课程。
  LocalWipe('widgets', _identity, (_) => WidgetSnapshot.clear()),
  // App 自带的插件记下的，如记忆。
  LocalWipe('plugins', _person, (c) => c.read(pluginStorageProvider).clearFiles()),
  LocalWipe('chats', _person, (c) => c.read(chatStoreProvider).clear()),
  LocalWipe('agenda', _person, (c) => c.read(agendaStoreProvider).clear()),
  LocalWipe('handins', _person, (c) => c.read(handinStoreProvider).clear()),
  LocalWipe('obe', _person, (c) async {
    await c.read(obeStoreProvider).clear();
    await forgetObeAccounts(c.read(secretStoreProvider));
  }),
  // 邮箱的授权码、草稿与存下的邮件，迷你应用整理邮件的记录、给它们的新邮件。
  LocalWipe('mail', _person, (c) async {
    await forgetMail(c.read(secretStoreProvider), c.read(mailStoreProvider), c.read(preferencesProvider));
    await c.read(forgetAppMailProvider)();
  }),
  // 始终允许的规则、确认过的声明、提交过的事项与判断日志，是这个人的同意。办理方式与核对模型是偏好，留着。
  LocalWipe('authorization', _person, (c) async {
    await forgetAuthorization(c.read(preferencesProvider));
    await c.read(authLogProvider).clear();
  }),
  // 自动任务会以这个学号替人预约、报名，不能在另一个学号下接着办。
  LocalWipe('tasks', _identity, (c) => c.read(taskStoreProvider).clear()),
  // 单独办事的 Agent 与没送到的消息，同上。
  LocalWipe('agents', _identity, (c) async {
    await c.read(agentRecordsProvider).clear();
    await c.read(agentMailProvider).clear();
  }),
  // 交上去的申请表里是这个学号的信息与同行的人。
  LocalWipe('applications', _identity, (c) => c.read(hallHistoryProvider).clear()),
  // 挂过号、约了哪科的放号提醒。
  LocalWipe('hospital', _identity, (c) async {
    for (final key in HospitalKeys.all) {
      await c.read(preferencesProvider).remove(key);
    }
  }),
  // 填到一半的申请表，和替他记住的上次选择：场地、同伴、访客的审批人、缴费的数。
  LocalWipe('forms', _identity, (c) async {
    for (final key in [RepairKeys.drafts, hallDraftsKey, visitorLastKey, ...BookingKeys.all, ...LastFee.keys]) {
      await c.read(preferencesProvider).remove(key);
    }
  }),
  // 打开过什么、常去哪个食堂。
  LocalWipe('usage', _identity, (c) => forgetUsage(c.read(preferencesProvider))),
];
