/// App 没开着（或开着但没打开这个应用）时跑迷你应用：收到短信、点了通知按钮。
///
/// 不画界面，只跑应用的顶层代码——`sms.on` 回看收件箱、`notifications` 对通知、按钮的
/// `onPress`——没事可做了就关。
///
/// **同一时刻只有一方在写应用的存储。**能力层的存储在各自 isolate 里有内存副本，两边同时
/// 写会互相盖掉。所以和后台取数一样（见 background/worker.dart）：App 的界面 isolate 还在
/// 时，后台不自己跑，交给界面那边——应用开着就交给开着的那份，没开就在那边不出界面地跑。
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../background/isolate_lock.dart';
import '../capabilities/campus/common.dart';
import '../capabilities/capability.dart';
import '../capabilities/registry.dart';
import '../reminders/reminder_plan.dart';
import '../services.dart';
import '../state/plugins.dart' show warmHooksProvider;
import '../state/settings.dart';
import '../state/capabilities.dart';
import 'apps.dart';
import 'engine.dart';
import 'user_apps.dart';

/// WorkManager 的任务名，安卓那边收到短信时排（packages/rucgo_device 的 SmsReceiver）。
const miniAppSmsTask = 'miniapp-sms';

/// 定时叫醒用了 every() 的应用（WorkManager 周期任务，最短 15 分钟一次）。
const miniAppTimerTask = 'miniapp-timer';

/// 应用请 App 到点叫醒它（clock.wake），任务名后面接应用的调用方编号。
const miniAppClockTask = 'miniapp-clock';

/// 叫醒的范围里表示「定时」的那个，和权限范围放在一处传。
const timerWake = '\$timer';

/// 叫醒的范围里表示「有新的某类事件」的，后面接事件类别，如 `$event:card.trade`。
const eventWake = '\$event:';

/// 界面 isolate 登记的端口名。
const _portName = 'rucgo.miniapp';

/// 后台问「在不在」到收到回话的时限。端口在界面 isolate 没注销就没了时仍留在名册上。
const _answerWithin = Duration(seconds: 5);

/// 一次叫醒交给哪些应用：给了 [caller] 就是那一个，否则是用到 [scope] 的全部内置应用。
List<MiniAppManifest> _targets(String? caller, String? scope) => [
      for (final app in allMiniApps)
        if (caller != null
            ? app.caller == caller
            : scope == null ||
                switch (scope) {
                  timerWake => app.every != null,
                  _ when scope.startsWith(eventWake) => app.events.contains(scope.substring(eventWake.length)),
                  _ => app.scopes.contains(scope),
                })
          app,
    ];

/// 后台 isolate 的入口：收到短信（[scope] 为 `sms:read`）或点了 [caller] 的通知按钮 [action]。
Future<void> wakeMiniApps({String? caller, String? scope, String? action}) async {
  if (await _handOff((caller, scope, action))) return;
  // 和后台取数、别的叫醒轮流用 Cookie 罐（见 isolate_lock.dart）。
  await withIsolateLock(cookieLock, () async {
    await _prepareIsolate();
    // 后台 isolate 里名册是空的：用户做的应用要先读出来。
    if (UserApps.installed.isEmpty) await UserApps.load();
    final services = _school(_services);
    // 学校数据与界面同一套 provider；后台用到时才登录、建容器。
    ProviderContainer? container;
    final registry = appCapabilities(
      spaces: () async => (await services()).reserve,
      campus: CampusData(_school(() async =>
          container = ProviderContainer(
              retry: (_, _) => null, overrides: [...(await services()).overrides, warmHooksProvider.overrideWithValue(false)]))),
      cookies: () async => (await services()).store.jar,
    );
    try {
      for (final app in _targets(caller, scope)) {
        await runMiniAppWithoutUi(app, registry, action: action);
      }
    } finally {
      MiniAppWarm.stopAll();
      container?.dispose();
    }
  });
}

/// 学校系统用到时才登录：只读短信、点通知按钮的不用开 Cookie 罐。
Future<T> Function() _school<T>(Future<T> Function() open) {
  Future<T>? opened;
  return () => opened ??= open();
}

Future<AppServices> _services() async {
  final preferences = await openPreferences();
  final userAgent = preferences.getString(SettingKeys.userAgent);
  if (userAgent == null) throw const CapabilityError(CapabilityError.notSignedIn, '尚未登录');
  return AppServices.open(preferences: preferences, userAgent: userAgent, webView: false);
}

/// 不出界面地跑一遍 [app]，没事可做了（或到了 [timeout]）就关。
Future<void> runMiniAppWithoutUi(MiniAppManifest app, CapabilityRegistry registry,
    {String? action, Duration timeout = const Duration(seconds: 25), (String, String)? code}) async {
  final (runtime, bundle) = code ?? await loadMiniAppCode(app);
  final caller = _BackgroundCaller(app);
  final host = await MiniAppHost.start(
    runtime: runtime,
    bundle: bundle,
    capabilities: (name, args) => registry.call(name, args, caller),
    onLog: (level, text) => debugPrint('[${app.id}] $level: $text'),
    mount: false,
  );
  try {
    if (action != null) host.action(action);
    await host.whenIdle(timeout: timeout);
  } finally {
    host.dispose();
  }
}

/// 一直开着、不出界面的一份：改了 App 的应用（after / before）每次 Remi 提问都要跑，
/// 每次冷启动太慢。只在界面 isolate 里；应用的界面开着时交给界面那份，这份关掉，免得两份
/// 同时写存储。
abstract final class MiniAppWarm {
  static final _hosts = <String, Future<MiniAppHost>>{};

  /// 起好这一份（已经有就不再起）。
  static Future<MiniAppHost> start(MiniAppManifest app, CapabilityRegistry registry) =>
      _hosts[app.id] ??= () async {
        final (runtime, bundle) = await loadMiniAppCode(app);
        final caller = _BackgroundCaller(app);
        return MiniAppHost.start(
          runtime: runtime,
          bundle: bundle,
          capabilities: (name, args) => registry.call(name, args, caller),
          onLog: (level, text) => debugPrint('[${app.id}] $level: $text'),
          mount: false,
        );
      }();

  /// 把按钮编号交给应用：界面开着交给界面那份（并关掉这份）；否则交给这份（没起就起）。
  static Future<void> send(MiniAppManifest app, String action, CapabilityRegistry Function() registry) async {
    if (deliverToOpenMiniApp(app, action)) {
      stop(app.id);
      return;
    }
    final host = await start(app, registry());
    if (host.error case final String error) {
      stop(app.id);
      throw StateError(error);
    }
    host.action(action);
  }

  /// 已经起了就交给它，返回 true。
  static bool deliver(MiniAppManifest app, String? action) {
    final host = _hosts[app.id];
    if (host == null) return false;
    host.then((h) => action == null ? h.wake() : h.action(action), onError: (_) {});
    return true;
  }

  static void stopAll() => [..._hosts.keys].forEach(stop);

  static void stop(String id) => _hosts.remove(id)?.then((h) => h.dispose());
}

/// 没有界面可问：要用户确认的能力一律不做。
class _BackgroundCaller implements CapabilityCaller {
  _BackgroundCaller(this.app);

  final MiniAppManifest app;

  @override
  String get id => app.caller;

  @override
  String get name => app.name;

  @override
  Set<String> get scopes => app.scopes;

  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

Future<bool> _handOff((String?, String?, String?) wake) async {
  final foreground = IsolateNameServer.lookupPortByName(_portName);
  if (foreground == null) return false;
  final answer = ReceivePort();
  try {
    final (caller, scope, action) = wake;
    foreground.send((caller, scope, action, answer.sendPort));
    return await answer.first.timeout(_answerWithin, onTimeout: () => false) == true;
  } finally {
    answer.close();
  }
}

/// 后台 isolate 里插件、时区、通知插件都要自己准备。
Future<void> _prepareIsolate() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  tz.initializeTimeZones();
  final zone = await FlutterTimezone.getLocalTimezone();
  tz.setLocalLocation(tz.getLocation(zone.identifier));
  await FlutterLocalNotificationsPlugin().initialize(
    settings: const InitializationSettings(android: AndroidInitializationSettings('ic_notification')),
    onDidReceiveBackgroundNotificationResponse: miniAppNotificationResponse,
  );
}

/// 通知按钮（不打开 App 的那种）被点了。flutter_local_notifications 在它自己的后台 isolate
/// 里调这个，App 开着时也是。
@pragma('vm:entry-point')
Future<void> miniAppNotificationResponse(NotificationResponse response) async {
  final id = response.actionId;
  if (id == null || id.isEmpty) return;
  if (ReminderTarget.decode(id) case OpenMiniApp(:final caller, :final action?)) {
    await wakeMiniApps(caller: caller, action: action);
  }
}

/// 界面这一侧：登记端口，接后台交过来的叫醒。由外壳在界面起来时 [start]、销毁时 [stop]。
class MiniAppForeground {
  MiniAppForeground._(this._port);

  final ReceivePort _port;

  static MiniAppForeground start(CapabilityRegistry Function() registry) {
    final port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_portName);
    IsolateNameServer.registerPortWithName(port.sendPort, _portName);
    port.listen((message) {
      if (message case (final String? caller, final String? scope, final String? action, final SendPort answer)) {
        answer.send(true);
        for (final app in _targets(caller, scope)) {
          unawaited(deliver(app, action, registry));
        }
      }
    });
    return MiniAppForeground._(port);
  }

  /// 把通知按钮、磁贴按钮交给应用：开着就交给开着的那份，没开着就不出界面跑一遍。
  static Future<void> deliver(MiniAppManifest app, String? action, CapabilityRegistry Function() registry) async {
    if (deliverToOpenMiniApp(app, action)) return;
    if (MiniAppWarm.deliver(app, action)) return;
    // 上一遍还在跑：跑完再来一遍（新短信可能是在它读完收件箱之后到的）。
    final previous = runningInBackground[app.id];
    final run = () async {
      await previous;
      if (deliverToOpenMiniApp(app, action)) return;
      await runMiniAppWithoutUi(app, registry(), action: action);
    }();
    runningInBackground[app.id] = run;
    try {
      await run;
    } finally {
      if (runningInBackground[app.id] == run) unawaited(runningInBackground.remove(app.id));
    }
  }

  void stop() {
    IsolateNameServer.removePortNameMapping(_portName);
    _port.close();
  }
}
