import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth/session_manager.dart';
import 'auth/session_store.dart';
import 'design/motion.dart';
import 'design/theme.dart';
import 'design/tokens.dart';
import 'l10n/l10n.dart';
import 'net/http_client.dart';
import 'reminders/notification_port.dart';
import 'reminders/reminder_observer.dart';
import 'reminders/reminder_scheduler.dart';
import 'reminders/reminder_settings.dart';
import 'state/dependencies.dart';
import 'state/settings.dart';
import 'systems/booking/booking_repository.dart';
import 'systems/cache.dart';
import 'systems/downloads.dart';
import 'systems/graduate/graduate_repository.dart';
import 'systems/hall/hall_repository.dart';
import 'systems/activities/activities_repository.dart';
import 'systems/reserve/reserve_repository.dart';
import 'systems/local_data.dart';
import 'systems/portal/portal_repository.dart';
import 'systems/news/news_repository.dart';
import 'systems/smartcard/exchange_log.dart';
import 'systems/finance/finance_repository.dart';
import 'systems/smartcard/smartcard_repository.dart';
import 'systems/undergraduate/undergraduate_repository.dart';
import 'ui/app_restart.dart';
import 'ui/app_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 内容铺到状态栏与导航条底下。安卓 15 起新版 targetSdk 强制如此，旧系统上这里
  // 打开同样的效果；系统栏的图标颜色由各页面的 RucSystemBars 定。
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // 液态玻璃与渐进模糊的着色器先读进内存，免得第一帧闪白或卡一下。
  await LiquidGlassWidgets.initialize();
  await ProgressiveBlur.preload();

  final store = await SessionStore.open();

  // 设置在第一帧之前读进内存：主题与语言一开始就是对的，不先按默认画一下再跳。
  final preferences = await SharedPreferencesWithCache.create(
    cacheOptions: SharedPreferencesWithCacheOptions(allowList: SettingKeys.all),
  );

  // 字体不是 pub 包，它的许可证不会自动出现在「开源许可」里，要自己登记。
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
        ['Manrope'], await rootBundle.loadString('assets/fonts/Manrope-OFL.txt'));
  });

  // 原生请求沿用 WebView 的 User-Agent。部分校内系统与其前置的防护设备会把
  // 会话与 UA 松散绑定，登录用一个 UA、取数用另一个 UA 会得到无从解释的
  // 401。这一行消除该类问题。
  final userAgent = await InAppWebViewController.getDefaultUserAgent();

  final http = RucHttp(jar: store.jar, userAgent: userAgent);
  final sessions = SessionManager(store: store, http: http);
  final downloads = Downloads(http);

  // 落盘缓存只给课表与校历，门槛见 JsonCache。两个系统各存各的。
  final graduateCache = await JsonCache.open('graduate');
  final portalCache = await JsonCache.open('portal');
  // 校园卡这一份不存接口返回，只存扫一扫与付款码轮询的收发记录。
  final smartcardLocal = await JsonCache.open('smartcard');

  // 账号记录（有哪些身份、各是什么层次）单独一个目录，换身份时不跟着校历一起清。
  final accountCache = await JsonCache.open('account');
  final support = (await getApplicationSupportDirectory()).path;
  final portal = PortalRepository(sessions, downloads, portalCache, accountCache,
      avatars: Directory('$support/avatar'));
  final graduate = GraduateRepository(sessions, graduateCache,
      tintSlots: CoursePalette.count);
  // 卡面照片单放一个目录，不进 JsonCache：它是图片，而且换身份、退出时要删掉。
  final photos = Directory('$support/card-photo');
  final smartcard =
      SmartcardRepository(sessions, ExchangeLog(smartcardLocal), photos);
  final news = NewsRepository(sessions);
  final booking = BookingRepository(sessions);
  final hall = HallRepository(sessions);
  final reserve = ReserveRepository(sessions);
  final activities = ActivitiesRepository(sessions);
  // 缴费与发放存的是去掉了学号、银行卡号的回包，见 keepDisplayedFields。
  final finance = FinanceRepository(sessions, await JsonCache.open('finance'));
  final undergraduate = UndergraduateRepository(
      sessions, await JsonCache.open('undergraduate'),
      tintSlots: CoursePalette.count);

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

  // 仓库在外面只造一份：换身份时重建的是界面与 provider 的状态，仓库里该丢的东西
  // 由换身份那一步自己清掉（见 IdentitySwitch）。
  runApp(LiquidGlassWidgets.wrap(
    // 玻璃的深浅跟着 MaterialApp 的主题走，不另判断系统的深色模式。
    brightnessResolver: Theme.maybeBrightnessOf,
    child: AppRestart(
      builder: (key) => ProviderScope(
        key: key,
        // 不自动重试失败的 provider（Riverpod 3 默认会）。失败要显示出来、由人决定
        // 重试；静默地反复重发，会话失效时还会一遍遍去敲认证方。
        retry: (_, _) => null,
        // 取到课表、预约、活动、余额、电量时排提醒，见 ReminderObserver。
        observers: [ReminderObserver(reminders)],
        overrides: [
          preferencesProvider.overrideWithValue(preferences),
          localDataUsageProvider
              .overrideWithValue(LocalDataUsage(Directory(support))),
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
          reminderTapsProvider.overrideWithValue(notifications),
        ],
        child: const RucGoApp(),
      ),
    ),
  ));
}

/// 两套主题各造一次。每次 build 都新造的话，主题扩展是新对象、[ThemeData] 判为不
/// 等，MaterialApp 就会在两份内容相同的主题之间放一遍过渡动画，期间每一帧整棵树
/// 都要重建。
final _lightTheme = rucTheme(Brightness.light);
final _darkTheme = rucTheme(Brightness.dark);

class RucGoApp extends ConsumerWidget {
  const RucGoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 只看主题与语言：设置里别的开关（付款码调亮、验证范围）变了，不该重建整个
    // MaterialApp。
    final (theme, locale) =
        ref.watch(settingsProvider.select((s) => (s.theme, s.locale)));
    return MaterialApp(
      onGenerateTitle: (context) => L10n.of(context).appTitle,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: locale,
      themeMode: theme,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      // 切深浅色时整套颜色一起过渡，与别处元素变化同一档快慢。
      themeAnimationDuration: Motion.enter,
      themeAnimationCurve: Motion.enterCurve,
      home: const AppShell(),
    );
  }
}
