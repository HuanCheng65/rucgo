/// 应用级的依赖：Cookie 罐、HTTP、各系统的仓库、提醒的排程器。
///
/// 前台（`main`）与后台取数（`background/worker.dart`）各在自己的 isolate 里造一份，
/// 造法相同，只差两处：后台不碰 WebView，User-Agent 用前台存下的那一份。
library;

import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent/chat_store.dart';
import 'agent/hall_history.dart';
import 'agent/tasks/task_store.dart';
import 'auth/session_manager.dart';
import 'auth/session_store.dart';
import 'auth/token_vault.dart';
import 'calendar/calendar_port.dart';
import 'calendar/calendar_sync.dart';
import 'design/tokens.dart';
import 'net/http_client.dart';
import 'reminders/notification_port.dart';
import 'reminders/reminder_scheduler.dart';
import 'reminders/reminder_settings.dart';
import 'agent/memory.dart';
import 'state/assistant.dart' show assistantMemoryProvider;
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
  });

  final SharedPreferencesWithCache preferences;
  final ChatStore chats;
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

  /// [webView] 为 false 时是后台：会话失效不去 WebView 里重采，见
  /// [SessionManager.webView]。
  static Future<AppServices> open({
    required SharedPreferencesWithCache preferences,
    required String userAgent,
    required bool webView,
  }) async {
    final store = await SessionStore.open();
    final http = RucHttp(jar: store.jar, userAgent: userAgent);
    final support = (await getApplicationSupportDirectory()).path;
    final sessions = SessionManager(
      store: store,
      http: http,
      webView: webView,
      // 与 Cookie 罐同在应用私有目录，见 TokenVault。
      tokens: FileTokenVault(File('$support/storage-tokens.json')),
    );
    final downloads = Downloads(http);

    // 落盘缓存只给课表与校历，门槛见 JsonCache。两个系统各存各的。
    final graduateCache = await JsonCache.open('graduate');
    final portalCache = await JsonCache.open('portal');
    // 校园卡这一份不存接口返回，只存扫一扫与付款码轮询的收发记录。
    final smartcardLocal = await JsonCache.open('smartcard');

    // 账号记录（有哪些身份、各是什么层次）单独一个目录，换身份时不跟着校历一起清。
    final accountCache = await JsonCache.open('account');
    // 卡面照片单放一个目录，不进 JsonCache：它是图片，而且换身份、退出时要删掉。
    final photos = Directory('$support/card-photo');

    // 提醒的排程器同样在外面：换身份时界面重建，排好的闹钟由换身份那一步撤掉，
    // 不随界面丢。通知用的语言跟着设置走。
    final notifications = await LocalNotifications.open();
    final reminders = ReminderScheduler(
      port: notifications,
      settings: ReminderSettings(preferences),
      locale: () => switch (preferences.getString(SettingKeys.locale)) {
        null => null,
        final code => Locale(code),
      },
    );

    // 对话记录一个进程只开一份：写入一条接一条，不交错。以前「使用记忆」记下的问答
    // 存档迁进来；到期的删掉。后台只用任务对话，不动它。
    final chats = FileChatStore(Directory('$support/assistant/chats'));
    if (webView) {
      await migrateOldConversations(Directory('$support/assistant/conversations'), chats);
      await pruneChats(chats, ChatHistorySettings.read(preferences).keep, now: DateTime.now());
    }

    return AppServices._(
      preferences: preferences,
      chats: chats,
      store: store,
      sessions: sessions,
      downloads: downloads,
      support: support,
      portal: PortalRepository(sessions, downloads, portalCache, accountCache,
          avatars: Directory('$support/avatar')),
      graduate: GraduateRepository(sessions, graduateCache, tintSlots: CoursePalette.count),
      smartcard: SmartcardRepository(sessions, ExchangeLog(smartcardLocal), photos),
      news: NewsRepository(sessions),
      booking: BookingRepository(sessions),
      hall: HallRepository(sessions),
      reserve: ReserveRepository(sessions),
      activities: ActivitiesRepository(sessions),
      // 缴费与发放存的是去掉了学号、银行卡号的回包，见 keepDisplayedFields。
      finance: FinanceRepository(sessions, await JsonCache.open('finance')),
      undergraduate: UndergraduateRepository(
          sessions, await JsonCache.open('undergraduate'),
          tintSlots: CoursePalette.count),
      notifications: notifications,
      reminders: reminders,
      calendar: CalendarSync(port: DeviceCalendarPort(), prefs: preferences),
      snapshots: DiskSnapshots(await JsonCache.open('sources')),
    );
  }

  /// 填进 ProviderScope（前台）或 ProviderContainer（后台）的那些。
  List<Override> get overrides => [
        preferencesProvider.overrideWithValue(preferences),
        snapshotStoreProvider.overrideWithValue(snapshots),
        localDataUsageProvider.overrideWithValue(LocalDataUsage(Directory(support))),
        assistantMemoryProvider.overrideWithValue(FileMemoryStore(Directory('$support/assistant/memory'))),
        chatStoreProvider.overrideWithValue(chats),
        authLogProvider.overrideWithValue(FileAuthLog(File('$support/assistant/auth_log.jsonl'))),
        hallHistoryProvider.overrideWithValue(FileHallHistory(File('$support/assistant/hall_history.json'))),
        taskStoreProvider.overrideWithValue(NoticeCancellingTaskStore(
          FileTaskStore(Directory('$support/assistant/tasks')),
          cancel: (task) async {
            await notifications.cancel(taskNoticeId(task.id));
            for (final p in task.planned) {
              await notifications.cancel(p.id);
            }
          },
        )),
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
