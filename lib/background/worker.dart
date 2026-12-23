/// 后台取数：每两小时由系统的 WorkManager 唤起一次，取余额、电量、成绩与日程，排
/// 提醒、刷新桌面小组件。
///
/// **同一时刻只有一方在写 Cookie 罐与设置。**两边各在自己的 isolate 里有一份罐子与
/// 设置的内存副本，PersistCookieJar 写盘是整表重写，两边同时写，后写的会把先写的
/// 盖掉。所以 App 开着（界面的 isolate 还在，哪怕退到了后台）时，后台不自己取，
/// 把这一次交给界面那边的容器去取，见 [ForegroundRefresh]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../capabilities/campus/common.dart';
import '../events/arrivals.dart';
import '../events/event_log.dart';
import '../events/event_observer.dart';
import '../miniapp/hosts.dart';
import '../mail/enough_mail_client.dart';
import '../mail/mail_account.dart';
import '../miniapp/user_apps.dart';
import '../miniapp/background.dart';
import '../reminders/notification_port.dart';
import '../reminders/reminder_observer.dart';
import '../reminders/reminder_scheduler.dart' show notificationL10n;
import '../services.dart';
import '../state/assistant_config.dart' show systemSecretStore;
import '../state/capabilities.dart';
import '../state/dependencies.dart';
import '../state/plugins.dart' show warmHooksProvider;
import '../state/mail.dart' show MailKeys;
import '../state/mail_tidy.dart' show mailTidyStore;
import '../state/settings.dart';
import '../widgets/widget_snapshot.dart';
import 'isolate_lock.dart';
import 'mail_watch.dart';
import 'refresh.dart';
import 'refresh_log.dart';

const _task = 'refresh';

/// 界面的 isolate 登记的端口名。
const _foregroundPort = 'rucgo.foreground';

/// 向系统登记周期任务。已经登记过的不重置下一次的时刻，但条件按这里的更新。
///
/// **要声明「需联网」。**不声明的话系统不保证任务运行期间放行网络：2026-11-30 模拟器
/// 上去掉这一条后，日程取到了，接着取余额时网络就被系统挡掉了。代价是系统要先验证
/// 这张网能上外网（向它的检测地址探一下）才算满足：国产手机用的是各自厂商在国内的
/// 检测地址，没问题；原生系统在国内若验证不过，任务会一直等。
Future<void> scheduleBackgroundRefresh() async {
  await Workmanager().initialize(backgroundDispatcher);
  await scheduleMiniAppTimer();
  await Workmanager().registerPeriodicTask(
    _task,
    _task,
    frequency: const Duration(hours: 2),
    constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
  );
}

/// 定时叫醒迷你应用（有应用用 every() 时）。15 分钟是 WorkManager 周期任务的下限；应用
/// 自己记着上次跑的时间，没到它要的间隔就不跑。没有这样的应用就撤掉。
Future<void> scheduleMiniAppTimer() async {
  final every = [for (final a in allMiniApps) ?a.every];
  if (every.isEmpty) {
    await Workmanager().cancelByUniqueName(miniAppTimerTask);
    return;
  }
  await Workmanager().registerPeriodicTask(
    miniAppTimerTask,
    miniAppTimerTask,
    frequency: every.reduce((a, b) => a < b ? a : b),
    constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
  );
}

/// 到 [at] 叫醒应用 [caller]（clock.wake）：一次性任务，每个应用一个名字，新的盖掉旧的。
/// 不要求联网：多半只是重算磁贴。夜里也叫，到了第二天的磁贴要马上变。
Future<void> scheduleMiniAppClock(String caller, DateTime at) => Workmanager().registerOneOffTask(
      '$miniAppClockTask:$caller',
      miniAppClockTask,
      initialDelay: at.difference(DateTime.now()),
      inputData: {'caller': caller},
      existingWorkPolicy: ExistingWorkPolicy.replace,
    );

/// 到 [at] 另跑一遍后台取数：自动任务里「课前 10 分钟」这类到点要查、要办的，两小时
/// 一遍赶不上。只留最近的一次（新的盖掉旧的）。
///
/// WorkManager 的一次性任务不是精确闹钟：系统打盹（Doze）时会推到下一个维护窗口，
/// 晚几分钟到十几分钟都可能。只通知的不走这里，提前排给系统的通知是准的。
Future<void> scheduleTaskWake(DateTime at) => _scheduleWake('task-wake', at);

/// 同 [scheduleTaskWake]，给插件登记的到点要做的事（见 state/triggers.dart）。
Future<void> scheduleTriggerWake(DateTime at) => _scheduleWake('trigger-wake', at);

Future<void> _scheduleWake(String name, DateTime at) {
  final raw = at.difference(DateTime.now());
  return Workmanager().registerOneOffTask(
    name,
    _task,
    initialDelay: raw.isNegative ? Duration.zero : raw,
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingWorkPolicy.replace,
  );
}

@pragma('vm:entry-point')
void backgroundDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    // 收到了迷你应用关心的短信：跑一遍用短信的应用。
    if (task == miniAppSmsTask) {
      await wakeMiniApps(scope: 'sms:read');
      return true;
    }
    // 应用要的到点叫醒（now('day') 到了第二天）。
    if (task == miniAppClockTask) {
      if (inputData?['caller'] case final String caller) await wakeMiniApps(caller: caller);
      return true;
    }
    // 定时：夜里（0–6 点）不跑，同后台取数。
    if (task == miniAppTimerTask) {
      if (DateTime.now().hour >= 6) await wakeMiniApps(scope: timerWake);
      return true;
    }
    // 新邮件：不用学校的 Cookie，不必和别的后台任务轮流。夜里同样不看。
    if (task == mailWatchTask) {
      if (DateTime.now().hour >= 6) await _watchMail();
      return true;
    }
    if (task != _task) throw ArgumentError('不认识的后台任务：$task');
    DartPluginRegistrant.ensureInitialized();
    final preferences = await openPreferences();
    DateTime? taskWake, triggerWake;
    final outcome = await _run(
      preferences,
      wakeAt: (at) async => taskWake = at,
      triggerWakeAt: (at) async => triggerWake = at,
    );
    // 交给前台的那次由前台自己记。
    if (outcome != RefreshOutcome.handedOff) {
      await RefreshRecord(DateTime.now(), outcome).write(preferences);
    }
    // 叫醒放到最后才登记：这一次可能正是上一个叫醒，同名替换会连正在跑的这一个一起
    // 撤掉。每一遍算的都是全部任务里最早的下一次，取最后算的那个。
    if (taskWake case final at? when at.isAfter(DateTime.now())) await scheduleTaskWake(at);
    if (triggerWake case final at? when at.isAfter(DateTime.now())) await scheduleTriggerWake(at);
    return true;
  });
}

Future<void> _watchMail() async {
  DartPluginRegistrant.ensureInitialized();
  final text = await systemSecretStore.read(MailKeys.accounts);
  if (text == null || text.isEmpty) return;
  final preferences = await openPreferences();
  if (UserApps.installed.isEmpty) await UserApps.load();
  final accounts = [for (final a in jsonDecode(text) as List<dynamic>) MailAccount.fromJson(a as Map<String, dynamic>)];
  final client = EnoughMailClient();
  final port = await LocalNotifications.open();
  var arrived = false;
  try {
    arrived = await watchMail(
      client: client,
      accounts: accounts,
      log: appEventLog,
      forApps: mailboxesForApps(accounts),
      restored: await mailTidyStore.restored(),
      preferences: preferences,
      port: port,
      l10n: notificationL10n(switch (preferences.getString(SettingKeys.locale)) {
        final code? => Locale(code),
        null => null,
      }),
    );
  } finally {
    client.disconnectAll();
    await port.dispose();
  }
  if (arrived) await wakeMiniApps(scope: '$eventWake${EventKinds.mail}');
}

Future<RefreshOutcome> _run(SharedPreferencesWithCache preferences,
    {required Future<void> Function(DateTime at) wakeAt, required Future<void> Function(DateTime at) triggerWakeAt}) async {
  // 0–6 点不取：这时发出的通知只会把人吵醒，而早上第一节课的提醒前一晚已经排好。
  if (DateTime.now().hour < 6) return RefreshOutcome.night;
  if (await ForegroundRefresh.handOff()) return RefreshOutcome.handedOff;
  // 和迷你应用的后台叫醒轮流用 Cookie 罐（见 isolate_lock.dart）。
  return withIsolateLock(cookieLock, () => _refresh(preferences, wakeAt: wakeAt, triggerWakeAt: triggerWakeAt));
}

Future<RefreshOutcome> _refresh(SharedPreferencesWithCache preferences,
    {required Future<void> Function(DateTime at) wakeAt, required Future<void> Function(DateTime at) triggerWakeAt}) async {
  final userAgent = preferences.getString(SettingKeys.userAgent);
  if (userAgent == null) return RefreshOutcome.noUserAgent;
  final services = await AppServices.open(
      preferences: preferences, userAgent: userAgent, webView: false);
  if (!await services.portal.hasAccount()) return RefreshOutcome.signedOut;

  // 观察者排提醒、写小组件的那些活在微任务里，取数返回时可能还没做完；isolate 一
  // 结束它们就没了。收集起来，等全部做完再返回。出错由这里接，记进调试页。
  final jobs = <Future<void>>[];
  // 这一遍比出了新事件的类别：取完再叫醒等着的应用（用这一遍的容器，不另开 Cookie 罐）。
  final arrived = <String>{};
  if (UserApps.installed.isEmpty) await UserApps.load();
  final container = ProviderContainer(
    retry: (_, _) => null,
    observers: [
      ReminderObserver(services.reminders, classesChanged: planClassTaskBatch, track: jobs.add),
      WidgetSnapshotObserver(track: jobs.add),
      EventObserver(appEventLog, arrived: (_, kinds) async => arrived.addAll(kinds), track: jobs.add),
    ],
    overrides: [...services.overrides, taskWakeProvider.overrideWithValue(wakeAt), triggerWakeProvider.overrideWithValue(triggerWakeAt), warmHooksProvider.overrideWithValue(false)],
  );
  try {
    // 取到一半 App 被打开了：界面那边从磁盘读的罐子与设置，这边再写就会互相盖掉。
    // 让出来，下一次由界面接手。
    final outcome = await refreshAll(container,
        yieldTo: () => IsolateNameServer.lookupPortByName(_foregroundPort) != null);
    while (jobs.isNotEmpty) {
      final batch = [...jobs];
      jobs.clear();
      await Future.wait(batch);
    }
    if (arrived.isNotEmpty) {
      await runEventTaskBatch(container, arrived);
      await runWaitingApps(
        arrived,
        appCapabilities(
          spaces: () async => services.reserve,
          campus: CampusData(() async => container),
          cookies: () async => services.store.jar,
        ),
      );
    }
    return outcome;
  } catch (e) {
    // 没预料到的错误：记下原文给调试页，再照原样抛给 WorkManager（它记为失败）。
    await RefreshRecord(DateTime.now(), RefreshOutcome.failed, '$e').write(preferences);
    rethrow;
  } finally {
    // 改数据的应用在这个 isolate 里各起了一份。
    MiniAppHosts.stopAll();
    container.dispose();
    services.dispose();
  }
}

/// 界面这一侧：登记一个端口，后台到点时把那一次交过来，在界面的容器里取。
///
/// 由外壳在界面起来时 [start]、销毁时 [stop]。
class ForegroundRefresh {
  ForegroundRefresh._(this._port, this._sub);

  final ReceivePort _port;
  final StreamSubscription<Object?> _sub;

  /// 后台问「在不在」到收到回话的时限。
  ///
  /// 登记的端口在界面的 isolate 没走 [stop] 就没了时（进程里的引擎被系统拆掉）
  /// 仍留在名册上，往上面发消息不报错、只是没人收。等不到回话就当界面不在。
  static const _answerWithin = Duration(seconds: 5);

  /// 后台等待前台取数完成的最长时间：超过后放行 WorkManager，避免长时间占着任务槽。
  static const _finishWithin = Duration(seconds: 90);

  static ForegroundRefresh start(ProviderContainer Function() container) {
    final port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_foregroundPort);
    IsolateNameServer.registerPortWithName(port.sendPort, _foregroundPort);
    // 订阅所有权移交给 ForegroundRefresh._sub，在 stop() 中取消。
    // ignore: cancel_subscriptions
    final sub = port.listen((message) {
      if (message is! SendPort) throw ArgumentError('前台刷新收到了不认识的消息：$message');
      // 两阶段回话：先立刻回 ack 表示前台活着并已接手（5 秒死端口检测），取数跑完
      // 再回 done，让 WorkManager 在取数期间保持 WakeLock、避免后台缓存态被系统冻结。
      message.send(true);
      unawaited(_refresh(container()).whenComplete(() => message.send(false)));
    });
    return ForegroundRefresh._(port, sub);
  }

  static Future<void> _refresh(ProviderContainer container) async {
    final preferences = container.read(preferencesProvider);
    try {
      // 界面这一侧不让出：登记端口的正是自己，照后台的条件判断，第一步之前就会停下。
      final outcome = await refreshAll(container);
      await RefreshRecord(DateTime.now(), outcome).write(preferences);
    } catch (e, st) {
      await RefreshRecord(DateTime.now(), RefreshOutcome.failed, '$e').write(preferences);
      developer.log('前台接手后台刷新失败：$e', name: 'worker', error: e, stackTrace: st);
    }
  }

  /// 名册上还是自己时才除名。换身份时外壳整个重建，新的一个先登记、旧的后销毁；
  /// 不看是谁就除名，会把新登记的那个除掉，之后后台以为界面不在、自己去取。
  void stop() {
    if (IsolateNameServer.lookupPortByName(_foregroundPort) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_foregroundPort);
    }
    unawaited(_sub.cancel());
    _port.close();
  }

  /// 后台这一侧：界面在就交过去，等它跑完再返回 true。
  static Future<bool> handOff() async {
    final foreground = IsolateNameServer.lookupPortByName(_foregroundPort);
    if (foreground == null) return false;
    final reply = ReceivePort();
    final iter = StreamIterator<Object?>(reply);
    try {
      foreground.send(reply.sendPort);
      final accepted = await iter.moveNext().timeout(_answerWithin);
      if (!accepted) return false;
      // 等前台把这次刷新跑完，期间由 WorkManager 保住 WakeLock。
      try {
        await iter.moveNext().timeout(_finishWithin);
      } on TimeoutException {
        // 已由前台接手；超时只释放 WorkManager，不重复执行后台取数。
      }
      return true;
    } on TimeoutException {
      // 名册上是一个已经没人收的端口，见 [_answerWithin]。
      IsolateNameServer.removePortNameMapping(_foregroundPort);
      return false;
    } finally {
      await iter.cancel();
      reply.close();
    }
  }
}
