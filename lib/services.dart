/// 应用级的依赖：Cookie 罐、HTTP、各系统的仓库、提醒的排程器。
///
/// 前台（`main`）与后台取数（`background/worker.dart`）各在自己的 isolate 里造一份，
/// 造法相同，只差两处：后台不碰 WebView，User-Agent 用前台存下的那一份。
library;

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent/chat_store.dart';
import 'capabilities/general/files.dart' show PluginFolders;
import 'agent/hall_history.dart';
import 'agent/tasks/task_store.dart';
import 'auth/session_manager.dart';
import 'auth/session_cipher.dart';
import 'auth/session_store.dart';
import 'auth/token_vault.dart';
import 'auth/topology.dart' show SystemId;
import 'calendar/calendar_port.dart';
import 'calendar/calendar_sync.dart';
import 'design/tokens.dart';
import 'net/http_client.dart';
import 'reminders/notification_port.dart';
import 'reminders/reminder_scheduler.dart';
import 'reminders/reminder_settings.dart';
import 'agent/memory.dart';
import 'state/agenda_book.dart';
import 'state/handin.dart';
import 'state/obe_book.dart';
import 'state/mail_tidy.dart' show forgetAppMail, forgetAppMailProvider;
import 'state/mailbox.dart' show FileMailStore, MailStore, mailStoreProvider, mailWatchSchedulerProvider;
import 'background/mail_watch.dart' show scheduleMailWatch;
import 'plugins/builtin/memory_plugin.dart' show MemoryPlugin;
import 'state/assistant_config.dart' show AssistantKeys;
import 'state/plugins.dart' show pluginStorageProvider;
import 'state/agents.dart';
import 'state/json_records.dart';
import 'state/chat_history.dart' show ChatHistorySettings, chatStoreProvider;
import 'state/authorization.dart';
import 'state/hall_history.dart';
import 'state/tasks.dart';
import 'state/dependencies.dart';
import 'state/snapshots.dart';
import 'state/settings.dart';
import 'systems/activities/activities_repository.dart';
import 'systems/booking/booking_repository.dart';
import 'systems/cache.dart';
import 'systems/downloads.dart';
import 'systems/finance/finance_repository.dart';
import 'systems/graduate/graduate_repository.dart';
import 'systems/hall/hall_repository.dart';
import 'systems/local_data.dart';
import 'systems/news/news_repository.dart';
import 'systems/portal/portal_repository.dart';
import 'systems/reserve/reserve_repository.dart';
import 'systems/smartcard/exchange_log.dart';
import 'systems/smartcard/smartcard_repository.dart';
import 'systems/undergraduate/undergraduate_repository.dart';

/// 设置存储。[SharedPreferencesWithCache] 只读写名单里的键，打开时要给全。界面与
/// 后台都从这里打开，旧键的迁移放在这里。
Future<SharedPreferencesWithCache> openPreferences() async {
  final preferences = await SharedPreferencesWithCache.create(
    cacheOptions: SharedPreferencesWithCacheOptions(allowList: SettingKeys.all),
  );
  await ReminderSettings(preferences).migrate();
  return preferences;
}

class AppServices {
  AppServices._({
    required this.preferences,
    required this.chats,
    required this.plugins,
    required this.store,
    required this.sessions,
    required this.downloads,
    required this.support,
    required this.portal,
    required this.graduate,
    required this.smartcard,
    required this.news,
    required this.booking,
    required this.hall,
    required this.reserve,
    required this.activities,
    required this.finance,
    required this.undergraduate,
    required this.notifications,
    required this.reminders,
    required this.calendar,
    required this.snapshots,
    required this.agenda,
    required this.handins,
    required this.obe,
    required this.mails,
  });

  final SharedPreferencesWithCache preferences;
  final ChatStore chats;

  /// 自动任务与单独办的事。
  late final TaskStore tasks = NoticeCancellingTaskStore(
    FileTaskStore(Directory('$support/assistant/tasks')),
    cancel: (task) async {
      await notifications.cancel(taskNoticeId(task.id));
      for (final p in task.planned) {
        await notifications.cancel(p.id);
      }
    },
    changed: taskChanges.ping,
  );
  final TaskChanges taskChanges = TaskChanges();

  /// 交上去的申请表，助手沿用上次时用。
  late final hallHistory = FileHallHistory(File('$support/assistant/hall_history.json'));
  final PluginFolders plugins;
  final SessionStore store;
  final SessionManager sessions;
  final Downloads downloads;
  final String support;
  final PortalRepository portal;
  final GraduateRepository graduate;
  final SmartcardRepository smartcard;
  final NewsRepository news;
  final BookingRepository booking;
  final HallRepository hall;
  final ReserveRepository reserve;
  final ActivitiesRepository activities;
  final FinanceRepository finance;
  final UndergraduateRepository undergraduate;
  final LocalNotifications notifications;
  final ReminderScheduler reminders;
  final CalendarSync calendar;

  /// 数据源落盘的快照，见 `state/snapshots.dart`。
  final DiskSnapshots snapshots;

  /// 存在本机的日程与待办，见 `state/agenda_book.dart`。
  final AgendaStore agenda;

  /// 要交的材料与提交记录，见 `state/handin.dart`。
  final HandinStore handins;

  /// OBE 作业里用户标过的，见 `state/obe_book.dart`。
  final ObeStore obe;
  /// 邮箱各文件夹最近的几十封，见 `state/mailbox.dart`。
  final MailStore mails;

  /// [webView] 为 false 时是后台：会话失效不去 WebView 里重采，见
  /// [SessionManager.webView]。
  static Future<AppServices> open({
    required SharedPreferencesWithCache preferences,
    required String userAgent,
    required bool webView,
  }) async {
    final supportDir = await getApplicationSupportDirectory();
    final support = supportDir.path;
    final storeFuture = SessionStore.open(base: supportDir);
    final cachesFuture = Future.wait([
      JsonCache.open('graduate', base: supportDir),
      JsonCache.open('portal', base: supportDir),
      JsonCache.open('smartcard', base: supportDir),
      JsonCache.open('account', base: supportDir),
      JsonCache.open('finance', base: supportDir),
      JsonCache.open('undergraduate', base: supportDir),
      JsonCache.open('sources', base: supportDir),
      JsonCache.open('agenda', base: supportDir),
      JsonCache.open('handin', base: supportDir),
      JsonCache.open('obe', base: supportDir),
      JsonCache.open('mail', base: supportDir),
    ]);
    final notificationsFuture = LocalNotifications.open();

    final store = await storeFuture;
    final caches = await cachesFuture;
    final notifications = await notificationsFuture;

    final http = RucHttp(jar: store.jar, userAgent: userAgent);
    final sessions = SessionManager(
      store: store,
      http: http,
      webView: webView,
      // 与 Cookie 罐同在应用私有目录、同一把密钥加密，见 TokenVault。
      tokens: FileTokenVault(File('$support/storage-tokens.json')),
    );
    final downloads = Downloads(http);

    // 落盘缓存只给课表与校历，门槛见 JsonCache。两个系统各存各的。
    final graduateCache = caches[0];
    final portalCache = caches[1];
    // 校园卡这一份不存接口返回，只存扫一扫与付款码轮询的收发记录。
    final smartcardLocal = caches[2];
    // 账号记录（有哪些身份、各是什么层次）单独一个目录，换身份时不跟着校历一起清。
    final accountCache = caches[3];
    final financeCache = caches[4];
    final undergraduateCache = caches[5];
    final sourcesCache = caches[6];
    // 用户自己的日程与待办，取不回来的，不在「清理缓存」之列。
    final agendaFiles = caches[7];
    final handinFiles = caches[8];
    // 卡面照片单放一个目录，不进 JsonCache：它是图片，而且换身份、退出时要删掉。
    final photos = Directory('$support/card-photo');

    // 提醒的排程器同样在外面：换身份时界面重建，排好的闹钟由换身份那一步撤掉，
    // 不随界面丢。通知用的语言跟着设置走。
    final reminders = ReminderScheduler(
      port: notifications,
      settings: ReminderSettings(preferences),
      locale: () => switch (preferences.getString(SettingKeys.locale)) {
        null => null,
        final code => Locale(code),
      },
    );

    // 对话记录一个进程只开一份：写入一条接一条，不交错。历史迁移与过期清理由
    // [maintainChats] 在首帧之后做，不挡冷启动。后台只用任务对话，不动它。
    final chats = FileChatStore(Directory('$support/assistant/chats'));

    // 记忆以前存在自己的目录里，现在和别的插件一样存在 plugins/ 下。
    final plugins = PluginFolders(() async => Directory('$support/plugins'));
    final memory = plugins.data('remi.memory');
    await moveEarlierMemory(Directory('$support/assistant/memory'), memory.files);
    // 「使用记忆」以前存在 Remi 的设置里。
    if (preferences.getBool(AssistantKeys.memory) case final use?) {
      await memory.settings.set(MemoryPlugin.useKey, use);
      await preferences.remove(AssistantKeys.memory);
    }

    final portal = PortalRepository(sessions, downloads, portalCache, accountCache,
        avatars: Directory('$support/avatar'));

    return AppServices._(
      preferences: preferences,
      chats: chats,
      plugins: plugins,
      store: store,
      sessions: sessions,
      downloads: downloads,
      support: support,
      portal: portal,
      graduate: GraduateRepository(sessions, graduateCache, tintSlots: CoursePalette.count),
      smartcard: SmartcardRepository(sessions, ExchangeLog(smartcardLocal), photos),
      news: NewsRepository(sessions),
      booking: BookingRepository(sessions),
      hall: HallRepository(sessions),
      reserve: ReserveRepository(sessions),
      activities: ActivitiesRepository(sessions),
      // 缴费与发放存的是去掉了学号、银行卡号的回包，见 keepDisplayedFields。
      finance: FinanceRepository(sessions, financeCache),
      undergraduate: UndergraduateRepository(
          sessions, undergraduateCache,
          tintSlots: CoursePalette.count,
          studentCode: () async => (await portal.account()).currentCode),
      notifications: notifications,
      reminders: reminders,
      calendar: CalendarSync(port: DeviceCalendarPort(), prefs: preferences),
      snapshots: DiskSnapshots(sourcesCache),
      agenda: FileAgendaStore(agendaFiles),
      handins: FileHandinStore(handinFiles),
      obe: FileObeStore(caches[9]),
      mails: FileMailStore(caches[10]),
    );
  }

  /// 首帧之后清理过期对话并迁入旧存档：不阻塞冷启动，失败只记日志不影响使用。
  Future<void> maintainChats() async {
    try {
      await migrateOldConversations(Directory('$support/assistant/conversations'), chats);
      await pruneChats(chats, tasks, ChatHistorySettings.read(preferences).keep, now: DateTime.now());
    } on Object catch (error) {
      developer.log('清理或迁移对话记录失败：$error', name: 'services');
    }
  }

  /// 以前版本留下的明文登录状态与申请表记录换成密文。各处用到时自己会换，这里补上用不到的：
  /// 不再打开的迷你应用、早已过期的教务凭据。
  Future<void> sealEarlierSessions() async {
    try {
      await hallHistory.seal();
      await sessions.tokens.read(SystemId.undergraduate);
      final cipher = await SessionCipher.shared();
      final apps = Directory('$support/capabilities');
      if (cipher == null || !await apps.exists()) return;
      await for (final app in apps.list()) {
        final cookies = Directory('${app.path}/cookies');
        if (app is Directory && await cookies.exists()) {
          await SealedCookieStorage(cookies.path, cipher: () async => cipher).init(true, false);
        }
      }
    } on Object catch (error) {
      developer.log('加密以前的登录状态失败：$error', name: 'services');
    }
  }

  /// 释放底层连接池与通知流（后台 Isolate 结束时调用，避免 keep-alive socket 残留）。
  void dispose() {
    sessions.http.close();
    unawaited(notifications.dispose());
  }

  /// 填进 ProviderScope（前台）或 ProviderContainer（后台）的那些。
  List<Override> get overrides => [
        preferencesProvider.overrideWithValue(preferences),
        snapshotStoreProvider.overrideWithValue(snapshots),
        agendaStoreProvider.overrideWithValue(agenda),
        handinStoreProvider.overrideWithValue(handins),
        obeStoreProvider.overrideWithValue(obe),
        mailStoreProvider.overrideWithValue(mails),
        mailWatchSchedulerProvider.overrideWithValue(scheduleMailWatch),
        forgetAppMailProvider.overrideWithValue(forgetAppMail),
        localDataUsageProvider.overrideWithValue(LocalDataUsage(Directory(support), getTemporaryDirectory)),
        pluginStorageProvider.overrideWithValue(plugins),
        chatStoreProvider.overrideWithValue(chats),
        agentMailProvider.overrideWithValue(FileJsonRecords(Directory('$support/assistant/agent_mail'))),
        agentRecordsProvider.overrideWithValue(FileJsonRecords(Directory('$support/assistant/agents'))),
        authLogProvider.overrideWithValue(FileAuthLog(File('$support/assistant/auth_log.jsonl'))),
        hallHistoryProvider.overrideWithValue(hallHistory),
        taskStoreProvider.overrideWithValue(tasks),
        taskChangesProvider.overrideWithValue(taskChanges),
        sessionStoreProvider.overrideWithValue(store),
        sessionManagerProvider.overrideWithValue(sessions),
        downloadsProvider.overrideWithValue(downloads),
        portalRepositoryProvider.overrideWithValue(portal),
        bookingRepositoryProvider.overrideWithValue(booking),
        graduateRepositoryProvider.overrideWithValue(graduate),
        hallRepositoryProvider.overrideWithValue(hall),
        reserveRepositoryProvider.overrideWithValue(reserve),
        activitiesRepositoryProvider.overrideWithValue(activities),
        smartcardRepositoryProvider.overrideWithValue(smartcard),
        newsRepositoryProvider.overrideWithValue(news),
        undergraduateRepositoryProvider.overrideWithValue(undergraduate),
        financeRepositoryProvider.overrideWithValue(finance),
        reminderSchedulerProvider.overrideWithValue(reminders),
        calendarEngineProvider.overrideWithValue(calendar),
        reminderTapsProvider.overrideWithValue(notifications),
      ];
}
