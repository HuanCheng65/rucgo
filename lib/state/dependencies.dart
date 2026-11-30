import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../calendar/calendar_sync.dart';
import '../reminders/notification_port.dart';
import '../reminders/reminder_scheduler.dart';
import '../systems/booking/booking_repository.dart';
import '../systems/downloads.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/graduate/graduate_repository.dart';
import '../systems/hall/hall_repository.dart';
import '../systems/local_data.dart';
import '../systems/news/news_repository.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/activities/activities_repository.dart';
import '../systems/reserve/reserve_repository.dart';
import '../systems/smartcard/smartcard_repository.dart';
import '../systems/undergraduate/undergraduate_repository.dart';

/// 应用级依赖。都要异步打开（Cookie 罐、缓存目录），所以在 `main` 里构造好，
/// 用 `ProviderScope.overrides` 填进来；没填就用到了是装配错误，直接抛。
///
/// 测试里同样用 overrides 换成假的，页面不必知道自己拿到的是哪一个。
Provider<T> _injected<T>(String name) => Provider<T>(
      (ref) => throw UnimplementedError('$name 要在 ProviderScope 里覆盖'),
      name: name,
    );

final sessionStoreProvider = _injected<SessionStore>('sessionStore');
final sessionManagerProvider = _injected<SessionManager>('sessionManager');
final downloadsProvider = _injected<Downloads>('downloads');
final portalRepositoryProvider = _injected<PortalRepository>('portal');
final bookingRepositoryProvider = _injected<BookingRepository>('booking');
final graduateRepositoryProvider = _injected<GraduateRepository>('graduate');
final hallRepositoryProvider = _injected<HallRepository>('hall');
final reserveRepositoryProvider = _injected<ReserveRepository>('reserve');
final activitiesRepositoryProvider = _injected<ActivitiesRepository>('activities');
final smartcardRepositoryProvider = _injected<SmartcardRepository>('smartcard');
final newsRepositoryProvider = _injected<NewsRepository>('news');
final undergraduateRepositoryProvider =
    _injected<UndergraduateRepository>('undergraduate');
final financeRepositoryProvider = _injected<FinanceRepository>('finance');

/// 提醒的排程器。在 ProviderScope 之外：换身份时界面重建，排好的闹钟不跟着丢。
final reminderSchedulerProvider = _injected<ReminderScheduler>('reminderScheduler');

/// 写系统日历的那一份。同样在 ProviderScope 之外：换身份时由换身份那一步删掉上一个
/// 人的日历。
final calendarEngineProvider = _injected<CalendarSync>('calendarEngine');

/// 点开了哪条提醒通知，由外壳去打开对应的页面。
final reminderTapsProvider = _injected<ReminderTaps>('reminderTaps');

/// 第几次登录。每完成一次登录加一。
///
/// **所有取远端数据的 provider 都 watch 它。**登录态是全应用共用的：在一处点了
/// 登录，别处停在「需要登录」的卡片也该跟着恢复，而不是各自再点一遍。它一变，
/// 依赖它的 provider 全部作废重取；已经有数据的那些在重取期间照旧显示旧值。
///
/// 不按认证方细分：登录一年也没几次，多重取几块数据的代价远小于让每个
/// provider 声明自己背后是哪个认证方。
final signInEpochProvider =
    NotifierProvider<SignInEpoch, int>(SignInEpoch.new, name: 'signInEpoch');

class SignInEpoch extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}
final preferencesProvider =
    _injected<SharedPreferencesWithCache>('preferences');
final localDataUsageProvider = _injected<LocalDataUsage>('localDataUsage');
