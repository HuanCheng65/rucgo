import 'events/arrivals.dart';
import 'events/event_log.dart';
import 'events/event_observer.dart';
import 'plugins/ui.dart';
import 'state/plugins.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'background/refresh.dart' show planClassTaskBatch;
import 'background/worker.dart';
import 'design/motion.dart';
import 'design/theme.dart';
import 'l10n/l10n.dart';
import 'miniapp/user_apps.dart';
import 'reminders/reminder_observer.dart';
import 'services.dart';
import 'state/calendar_sync.dart';
import 'state/settings.dart';
import 'widgets/widget_snapshot.dart';
import 'debug/frame_recorder.dart';
import 'miniapp/media_picker.dart';
import 'miniapp/page_opener.dart';
import 'state/capabilities.dart' show mediaPicker, pageOpener;
import 'ui/app_restart.dart';
import 'ui/welcome/app_entry.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 内容铺到状态栏与导航条底下。安卓 15 起新版 targetSdk 强制如此，旧系统上这里
  // 打开同样的效果；系统栏的图标颜色由各页面的 RucSystemBars 定。
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // 液态玻璃与渐进模糊的着色器先读进内存，免得第一帧闪白或卡一下。
  await LiquidGlassWidgets.initialize();
  await ProgressiveBlur.preload();

  // 设置在第一帧之前读进内存：主题与语言一开始就是对的，不先按默认画一下再跳。
  final preferences = await openPreferences();

  // 字体不是 pub 包，它的许可证不会自动出现在「开源许可」里，要自己登记。
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
        ['Manrope'], await rootBundle.loadString('assets/fonts/Manrope-OFL.txt'));
  });

  // 原生请求沿用 WebView 的 User-Agent。部分校内系统与其前置的防护设备会把
  // 会话与 UA 松散绑定，登录用一个 UA、取数用另一个 UA 会得到无从解释的
  // 401。这一行消除该类问题。存一份给后台取数：后台不起 WebView，问不到它。
  final userAgent = await InAppWebViewController.getDefaultUserAgent();
  if (preferences.getString(SettingKeys.userAgent) != userAgent) {
    await preferences.setString(SettingKeys.userAgent, userAgent);
  }

  final services = await AppServices.open(
      preferences: preferences, userAgent: userAgent, webView: true);

  // 用户自己做的应用：底栏、后台叫醒要先知道有哪些。
  await UserApps.load();
  // 应用里的 page.open 从界面这一侧推页面（后台 isolate 里没有）。
  pageOpener = const MiniAppPages();
  mediaPicker = const MiniAppMediaPicker();

  // 每两小时在后台取一次余额、电量、成绩与日程，见 background/worker.dart。
  await scheduleBackgroundRefresh();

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
        // 取到课表、预约、活动、余额、电量时排提醒，见 ReminderObserver；同时写给
        // 桌面小组件，见 WidgetSnapshotObserver。
        observers: [
          ReminderObserver(services.reminders, classesChanged: planClassTaskBatch),
          const WidgetSnapshotObserver(),
          // 打开 App、取到考试安排时同步系统日历，见 CalendarSyncObserver。
          const CalendarSyncObserver(),
          // 取到流水、通知时比出新事件，取到余额、电量时记读数，见 EventObserver。
          EventObserver(appEventLog, arrived: eventsArrivedForeground),
        ],
        overrides: services.overrides,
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
      // 调试页里的帧耗时记录要知道页面什么时候推入、退出。
      navigatorObservers: [FrameRecorder.instance.observer],
      // 插件包住的界面组件从这里找到内核（见 PluginWrap）。
      builder: (context, child) => PluginHost(kernel: ref.watch(pluginKernelProvider), child: child!),
      home: const AppEntry(),
    );
  }
}
