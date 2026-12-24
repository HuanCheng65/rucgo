import 'dart:typed_data';

import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/authorization.dart' show AuthLog;
import '../agent/chat_store.dart' show ChatStore;
import '../agent/hall_history.dart';
import '../agent/memory.dart';
import '../agent/tasks/task_store.dart';
import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../auth/topology.dart';
import '../calendar/calendar_sync.dart';
import '../net/http_client.dart';
import '../reminders/reminder_scheduler.dart';
import '../systems/downloads.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/graduate/graduate_repository.dart';
import '../systems/local_data.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/smartcard/smartcard_repository.dart';
import '../systems/undergraduate/undergraduate_repository.dart';
import '../widgets/widget_snapshot.dart';
import 'agenda_book.dart' show AgendaStore, agendaStoreProvider;
import 'handin.dart' show HandinStore, handinStoreProvider;
import 'obe.dart' show forgetObeAccounts;
import 'obe_book.dart' show ObeStore, obeStoreProvider;
import 'assistant_config.dart' show SecretStore, secretStoreProvider;
import 'mail.dart' show forgetMail;
import 'mail_tidy.dart' show forgetAppMailProvider;
import 'mailbox.dart' show MailStore, mailStoreProvider;
import 'assistant.dart' show assistantMemoryProvider;
import 'chat_history.dart' show chatStoreProvider;
import 'authorization.dart' show authLogProvider, forgetAuthorization;
import 'hall_history.dart';
import 'tasks.dart' show taskStoreProvider;
import 'dependencies.dart';
import 'snapshots.dart';
import 'usage_log.dart';
import 'proactive.dart' show forgetProactive;

/// 这个人名下的全部身份与现在登录的那一个，各带培养层次。存在本机，见
/// [PortalRepository.account]；仍 watch 登录代次，是为了第一次取的时候没登录、
/// 登录之后能接着取。
final accountProvider = FutureProvider<Account>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(portalRepositoryProvider).account();
}, name: 'account');

/// 当前身份的头像，图片的原始字节。
///
/// 给字节而不是文件：下拉重取时文件路径不变，按路径缓存的图片会一直显示旧的。
final avatarProvider = FutureProvider<Uint8List>((ref) async {
  final account = await ref.watch(accountProvider.future);
  final file =
      await ref.watch(portalRepositoryProvider).avatar(account.currentCode);
  return file.readAsBytes();
}, name: 'avatar');

/// 查微人大登录状态最多等多久。
const campusProbeLimit = Duration(seconds: 30);

/// 微人大现在登没登着。它是另一套账号，与统一身份认证各管各的。
///
/// 只认「会话失效」这一种答案为「没登录」；别的错照常抛出去显示，太久没有答案抛
/// [TimeoutException]。
final campusSignedInProvider = FutureProvider<bool>((ref) async {
  ref.watch(signInEpochProvider);
  try {
    await ref.watch(sessionManagerProvider).probe(campusSystem).timeout(campusProbeLimit);
    return true;
  } on SessionExpired {
    return false;
  }
}, name: 'campusSignedIn');

final identitySwitchProvider = Provider<IdentitySwitch>(
  (ref) => IdentitySwitch(
    store: ref.watch(sessionStoreProvider),
    sessions: ref.watch(sessionManagerProvider),
    portal: ref.watch(portalRepositoryProvider),
    graduate: ref.watch(graduateRepositoryProvider),
    undergraduate: ref.watch(undergraduateRepositoryProvider),
    smartcard: ref.watch(smartcardRepositoryProvider),
    downloads: ref.watch(downloadsProvider),
    finance: ref.watch(financeRepositoryProvider),
    reminders: ref.watch(reminderSchedulerProvider),
    assistantMemory: ref.watch(assistantMemoryProvider),
    conversations: ref.watch(chatStoreProvider),
    authLog: ref.watch(authLogProvider),
    tasks: ref.watch(taskStoreProvider),
    hallHistory: ref.watch(hallHistoryProvider),
    calendar: ref.watch(calendarEngineProvider),
    preferences: ref.watch(preferencesProvider),
    snapshots: ref.watch(snapshotStoreProvider),
    agenda: ref.watch(agendaStoreProvider),
    handins: ref.watch(handinStoreProvider),
    obe: ref.watch(obeStoreProvider),
    mails: ref.watch(mailStoreProvider),
    forgetAppMail: ref.watch(forgetAppMailProvider),
    secrets: ref.watch(secretStoreProvider),
  ),
  name: 'identitySwitch',
);

/// 切换身份与退出登录。
///
/// **身份是整个应用的**：切过去之后余额、课表、通知、成绩都换成那个学号的，与网页
/// 门户切换身份是同一个效果。所以切换不只是让 CAS 换人，还要把上一个身份留下的
/// 一切丢干净——各系统的会话 Cookie、本科教务存在本地的凭据、缓存的凭据头、校园
/// 卡的 `openid`、磁盘上的课表与校历。漏掉任何一样，新身份就会看到旧身份的数据，
/// 而且看起来只是「有点旧」。界面层的状态由调用方重启整个界面来丢。
class IdentitySwitch {
  IdentitySwitch({
    required this.store,
    required this.sessions,
    required this.portal,
    required this.graduate,
    required this.undergraduate,
    required this.smartcard,
    required this.downloads,
    required this.finance,
    required this.reminders,
    required this.assistantMemory,
    required this.conversations,
    required this.authLog,
    required this.tasks,
    required this.hallHistory,
    required this.calendar,
    required this.preferences,
    required this.snapshots,
    required this.agenda,
    required this.handins,
    required this.obe,
    required this.mails,
    required this.forgetAppMail,
    required this.secrets,
  });

  final SessionStore store;
  final SessionManager sessions;
  final PortalRepository portal;
  final GraduateRepository graduate;
  final UndergraduateRepository undergraduate;
  final SmartcardRepository smartcard;
  final Downloads downloads;
  final FinanceRepository finance;
  final ReminderScheduler reminders;
  final CalendarSync calendar;

  /// 本机的使用记录（见 [UsageLog]）存在这里。是这个人的习惯：退出、换身份都清掉。
  final SharedPreferencesWithCache preferences;

  /// 数据源落盘的快照（余额、成绩……）：是这个人的，退出、换身份都清掉。没有注入时是
  /// null（测试里）。
  final SnapshotStore? snapshots;

  /// 自己添加的日程与待办：是这个人的，退出时删掉；换身份（同一个人的另一个学号）不删。
  final AgendaStore agenda;
  final HandinStore handins;
  final ObeStore obe;

  /// OBE 的学号与密码在这里，退出时删掉；按身份分开存，换身份不删。
  final SecretStore secrets;

  /// 接进来的邮箱（授权码与草稿在 [secrets] 里）与存下的邮件：是这个人的，退出时删掉。
  final MailStore mails;

  /// 删掉迷你应用整理邮件的记录、给它们的新邮件。
  final Future<void> Function() forgetAppMail;

  /// 助手记下的事与对话记录。是这个人的，退出时删掉；换身份（同一个人的另一个学号）
  /// 不删。
  final MemoryStore assistantMemory;
  final ChatStore conversations;

  /// 助手的授权记录（始终允许的规则、确认过的声明、提交过的事项）与判断日志：是这个
  /// 人的同意，退出时删掉；与记忆一样，换身份不删。办理方式与核对模型是偏好，留着。
  final AuthLog authLog;

  /// 自动任务：会以这个学号替人预约、报名，退出、换身份都清掉，不能在另一个学号下
  /// 接着办。
  final TaskStore tasks;

  /// 交上去的申请表（各栏与同行的人）：是这个学号填过的，退出、换身份都清掉。
  final HallHistory hallHistory;

  /// 换成 [identity]。
  ///
  /// 次序照抄网页：先让门户把它设为主身份，再在 WebView 里走一遍 CAS 的校验地址，
  /// 由 CAS 换人。这一步必须在 WebView 里做：WebView 是登录态的正本，原生罐里的
  /// 只是搬过来的副本，只在原生侧换的话，下一次搬运就会被换回去。
  ///
  /// 最后向门户核对现在是谁。对不上就抛，不当作已经换好。
  Future<void> switchTo(Identity identity) async {
    await portal.setMainIdentity(identity);
    await _visit(PortalRepository.casSwitchUrl(identity));
    await _forgetOldIdentity();
    await store.harvest(casProvider.cookieOrigins);
    final now = await portal.currentCode();
    if (now != identity.code) {
      throw StateError('切换后门户里登录的是 $now，不是 ${identity.code}');
    }
    // 记下新的当前身份与它的培养层次。
    await portal.refreshAccount();
  }

  /// 退出：两侧的登录态、本地存储、磁盘缓存全清。
  Future<void> signOut() async {
    await sessions.clear();
    smartcard.forgetLanding();
    await clearCaches();
    await portal.forgetAccount();
    await reminders.forgetIdentity();
    await forgetProactive(preferences);
    await calendar.removeCalendar();
    await WidgetSnapshot.clear();
    await assistantMemory.clear();
    await conversations.clear();
    await agenda.clear();
    await handins.clear();
    await obe.clear();
    await forgetObeAccounts(secrets);
    await forgetMail(secrets, mails, preferences);
    await forgetAppMail();
    await forgetAuthorization(preferences);
    await authLog.clear();
    await tasks.clear();
    await hallHistory.clear();
    await forgetUsage(preferences);
    await snapshots?.clear();
  }

  /// 清掉能从学校系统再取回来的本机数据，即「存储空间」页列的那几类
  /// （[LocalDataKind]）。登录状态与身份记录不动。
  Future<void> clearCaches() async {
    await portal.forgetAvatars();
    await smartcard.forgetPhotos();
    await downloads.clear();
    await graduate.clearCache();
    await undergraduate.clearCache();
    await portal.clearCache();
    await smartcard.log.clear();
    await finance.forget();
    await snapshots?.clear();
  }

  Future<void> _forgetOldIdentity() async {
    await store.forgetSites(
      origins: [
        for (final system in systems) ...system.cookiePaths,
      ],
      // CAS 与门户刚在 WebView 里换成新身份；微人大是另一套账号，不归这里管。
      keepHosts: {'cas.ruc.edu.cn', 'my.ruc.edu.cn', 'v.ruc.edu.cn'},
      storageOrigins: [Uri.parse('https://jw.ruc.edu.cn/')],
    );
    await sessions.forgetCredentials();
    smartcard.forgetLanding();
    // 上一个人的课、预约、活动的提醒不能在新身份下照响。
    await reminders.forgetIdentity();
    await forgetProactive(preferences);
    // 系统日历里不能还留着上一个人的课与考试。开关留着，新身份登录后照常写。
    await calendar.removeCalendar();
    // 桌面上不能还摆着上一个人的余额与课程。
    await WidgetSnapshot.clear();
    await smartcard.forgetPhotos();
    await graduate.clearCache();
    await undergraduate.clearCache();
    await portal.clearCache();
    await finance.forget();
    // 打开过什么、常去哪个食堂，是上一个学号的；盘上的余额、成绩也是。
    await forgetUsage(preferences);
    // 自动任务按上一个学号的授权办事，换了学号不能接着办。
    await tasks.clear();
    // 交过的申请表里是上一个学号的信息与同行的人。
    await hallHistory.clear();
    await snapshots?.clear();
  }

  /// 在不可见的 WebView 里打开 [url]，等它落回门户。
  ///
  /// 落在 CAS 登录页说明统一身份认证本身没登录着，抛 [SessionExpired]，由界面
  /// 唤起登录。半分钟还没落地就抛超时，不无限等。
  Future<void> _visit(Uri url) async {
    final landed = Completer<void>();
    final headless = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(url.toString())),
      onLoadStop: (controller, at) {
        if (at == null || landed.isCompleted) return;
        final where = Uri.parse(at.toString());
        if (where.host == 'my.ruc.edu.cn') {
          landed.complete();
        } else if (where.host == 'cas.ruc.edu.cn' && where.path == '/cas/login') {
          landed.completeError(SessionExpired(portalSystem, url, where));
        }
      },
    );
    await headless.run();
    try {
      await landed.future.timeout(const Duration(seconds: 30));
    } finally {
      await headless.dispose();
    }
  }
}
