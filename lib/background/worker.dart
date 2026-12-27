/// 系统的 WorkManager 叫醒后台时走的入口。
///
/// 取数每两小时一次：取余额、电量、成绩与日程，排提醒、刷新桌面小组件。到点要 Remi 做的事另约
/// 时间叫醒，见 `due_jobs.dart`。App 开着时都交给 App 做，见 `foreground.dart`。
///
/// 每叫醒一次都要起一个引擎、连一次网，所以能合的合在一起：看新邮件的那次到了该取数的时候就接着取，
/// 取完数接着做到点了的。夜里不跑的，直接推到早上。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart' show SharedPreferencesAsync;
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
import '../l10n/l10n.dart';
import '../state/due.dart';
import 'due_jobs.dart';
import 'exact_alarm.dart';
import 'foreground.dart';
import 'isolate_lock.dart';
import 'mail_watch.dart';
import 'network.dart';
import 'refresh.dart';
import 'refresh_log.dart';

const _task = 'refresh';

/// 上一次取数是什么时候开始的。各 isolate 都要看到最新的，不经内存里那一份设置。
const _refreshedKey = 'background.refreshed';

/// 别的叫醒过了这么久就接着取数；自己的那次比它晚，有别的叫醒时轮不到。
const _refreshAfter = Duration(hours: 1, minutes: 45);
const _refreshBackup = Duration(hours: 2, minutes: 30);

Future<Duration> _sinceRefresh() async {
  final at = await SharedPreferencesAsync().getInt(_refreshedKey);
  return at == null ? const Duration(days: 1) : DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at));
}

/// 夜里（0–6 点）离早上还有多久，白天为空。
Duration? untilMorning(DateTime now) =>
    now.hour < quietUntil ? DateTime(now.year, now.month, now.day, quietUntil).difference(now) : null;

/// 向系统登记周期任务。已经登记过的不重置下一次的时刻，但条件按这里的更新。
///
/// **要声明「需联网」。**不声明的话系统不保证任务运行期间放行网络：2026-11-30 模拟器
/// 上去掉这一条后，日程取到了，接着取余额时网络就被系统挡掉了。代价是系统要先验证
/// 这张网能上外网（向它的检测地址探一下）才算满足：国产手机用的是各自厂商在国内的
/// 检测地址，没问题；原生系统在国内若验证不过，任务会一直等。
Future<void> scheduleBackgroundRefresh() async {
  await Workmanager().initialize(backgroundDispatcher);
  await scheduleMiniAppTimer();
  await _registerRefresh(ExistingPeriodicWorkPolicy.update, _refreshBackup);
}

/// [wait] 只管登记以后的第一次。
Future<void> _registerRefresh(ExistingPeriodicWorkPolicy policy, Duration wait) => Workmanager().registerPeriodicTask(
  _task,
  _task,
  frequency: const Duration(hours: 2),
  initialDelay: wait,
  constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
  existingWorkPolicy: policy,
);

/// 定时叫醒迷你应用（有应用用 every() 时）。15 分钟是 WorkManager 周期任务的下限；应用
/// 自己记着上次跑的时间，没到它要的间隔就不跑。没有这样的应用就撤掉。
///
/// 给了 [pause] 就过那么久再开始，会撤掉正在跑的这一次，放在最后调。
Future<void> scheduleMiniAppTimer({Duration? pause}) async {
  final every = [for (final a in allMiniApps) ?a.every];
  if (every.isEmpty) {
    await Workmanager().cancelByUniqueName(miniAppTimerTask);
    return;
  }
  await Workmanager().registerPeriodicTask(
    miniAppTimerTask,
    miniAppTimerTask,
    frequency: every.reduce((a, b) => a < b ? a : b),
    initialDelay: pause,
    constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
    existingWorkPolicy: pause == null ? ExistingPeriodicWorkPolicy.update : ExistingPeriodicWorkPolicy.replace,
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
    final night = untilMorning(DateTime.now());
    // 定时：夜里（0–6 点）不跑，同后台取数。
    if (task == miniAppTimerTask) {
      if (night != null) {
        if (UserApps.installed.isEmpty) await UserApps.load();
        await scheduleMiniAppTimer(pause: night);
      } else {
        await wakeMiniApps(scope: timerWake);
      }
      return true;
    }
    // 新邮件：不用学校的 Cookie，不必和别的后台任务轮流。夜里同样不看。
    if (task == mailWatchTask) {
      if (night != null) {
        await pauseMailWatch(night);
        return true;
      }
      // 手机没有网：什么也做不了，下一次再看。
      if (!await _online()) return true;
      try {
        await _watchMail();
      } finally {
        if (await _sinceRefresh() >= _refreshAfter) {
          await _runRefresh();
          await _registerRefresh(ExistingPeriodicWorkPolicy.replace, _refreshBackup);
        }
      }
      return true;
    }
    if (task == dueTask) {
      await runDueJob(online: await _online());
      return true;
    }
    if (task != _task) throw ArgumentError('不认识的后台任务：$task');
    // 别的叫醒刚取过。
    if (await _sinceRefresh() >= const Duration(hours: 1)) await _runRefresh(online: night != null || await _online());
    if (night != null) await _registerRefresh(ExistingPeriodicWorkPolicy.replace, night);
    return true;
  });
}

/// 后台自己要联网时，等到能用。App 开着时活多半交给它，不等。
Future<bool> _online() async {
  DartPluginRegistrant.ensureInitialized();
  return appOpen || await waitForNetwork();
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

/// App 开着时后台可以交过去的活。
final foregroundJobs = <String, ForegroundJob>{
  _task: refreshInApp,
  'due': dueInApp,
  'exact': (c) => dueInApp(c, onlyExact: true),
  'due.stop': stopDueInApp,
};

/// [online] 为 false：手机这时没有网，只排本机的提醒，不算取过。
Future<void> _runRefresh({bool online = true}) async {
  final started = DateTime.now();
  Future<void> write(RefreshOutcome outcome, [Object? error]) => backgroundLog.add(BackgroundRun(
    started,
    _task,
    outcome.name,
    took: DateTime.now().difference(started),
    error: error?.toString(),
  ));
  // 0–6 点不取：这时发出的通知只会把人吵醒，而早上第一节课的提醒前一晚已经排好。
  if (started.hour < quietUntil) return write(RefreshOutcome.night);
  final mark = SharedPreferencesAsync();
  if (online) await mark.setInt(_refreshedKey, started.millisecondsSinceEpoch);
  if (await handOff(_task, within: const Duration(minutes: 9)) case final handed?) {
    if (handed.result['outcome'] == RefreshOutcome.done.name) await runDueJob(woken: started);
    return;
  }
  DartPluginRegistrant.ensureInitialized();
  DueNext? next;
  L10n? l10n;
  try {
    final open = await inBackground((c, settle) async {
      // 取到一半 App 被打开了：界面那边从磁盘读的罐子与设置，这边再写就会互相盖掉。让出来，下一次由
      // 界面接手。有准时的任务要办，也让出来。
      final outcome = await refreshAll(c, yieldTo: () => appOpen || exactWaiting);
      await settle();
      await write(outcome);
      // 让出来的不算取过，下一次叫醒就接着取。
      if (outcome == RefreshOutcome.yielded) await mark.remove(_refreshedKey);
      // 连不上、要登录时不接着做，另约一次叫醒。取到了新的课表、比出了新记录，或上一次叫醒没约上，都要
      // 重新算下一次。
      next = outcome == RefreshOutcome.done && !await isolateLockHeld(dueLock)
          ? await runDueAfterRefresh(c, settle, started)
          : await nextDue(c);
      l10n = c.read(reminderSchedulerProvider).l10n;
    });
    if (!open) await write(RefreshOutcome.signedOut);
  } catch (e) {
    // 没预料到的错误：记下原文给调试页，再照原样抛给 WorkManager（它记为失败）。
    await write(RefreshOutcome.failed, e);
    if (!appOpen) await ensureDueWake();
    rethrow;
  }
  // 有人正在做到点的事时不约：做完的那一方会约。
  if (next case final next? when !appOpen && !await isolateLockHeld(dueLock)) {
    await scheduleDue(next, l10n!, const PlatformExactAlarm());
  }
}

/// 界面这一侧接过后台取数的那一次。不让出：开着的正是自己。
Future<Map<String, Object?>> refreshInApp(ProviderContainer c) async {
  final started = DateTime.now();
  Future<void> write(RefreshOutcome outcome, [Object? error]) => backgroundLog.add(BackgroundRun(
    started,
    _task,
    outcome.name,
    took: DateTime.now().difference(started),
    inApp: true,
    error: error?.toString(),
  ));
  try {
    final outcome = await refreshAll(c);
    await write(outcome);
    return {'outcome': outcome.name};
  } on Object catch (e) {
    await write(RefreshOutcome.failed, e);
    rethrow;
  }
}

/// 在后台的 isolate 里打开一份容器，拿着登录信息的锁跑 [body]。`settle` 等旁观者排提醒、写小组件、叫醒
/// 应用的活做完：isolate 一结束它们就没了。
///
/// 没登录、没打开过 App 的返回 false，不跑。
Future<bool> inBackground(Future<void> Function(ProviderContainer c, Future<void> Function() settle) body) =>
    // 和迷你应用的后台叫醒轮流用 Cookie 罐（见 isolate_lock.dart）。
    withIsolateLock(cookieLock, () async {
      final preferences = await openPreferences();
      final userAgent = preferences.getString(SettingKeys.userAgent);
      if (userAgent == null) return false;
      final services = await AppServices.open(preferences: preferences, userAgent: userAgent, webView: false);
      if (!await services.portal.hasAccount()) {
        services.dispose();
        return false;
      }
      final jobs = <Future<void>>[];
      // 比出了新事件的类别：叫醒等着的应用（用这一遍的容器，不另开 Cookie 罐）。
      final arrived = <String>{};
      if (UserApps.installed.isEmpty) await UserApps.load();
      final container = ProviderContainer(
        retry: (_, _) => null,
        observers: [
          ReminderObserver(services.reminders, classesChanged: planClassTaskBatch, track: jobs.add),
          WidgetSnapshotObserver(track: jobs.add),
          EventObserver(appEventLog, arrived: (_, kinds) async => arrived.addAll(kinds), track: jobs.add),
        ],
        overrides: [...services.overrides, warmHooksProvider.overrideWithValue(false)],
      );
      Future<void> settle() async {
        while (jobs.isNotEmpty) {
          final batch = [...jobs];
          jobs.clear();
          await Future.wait(batch);
        }
        if (arrived.isEmpty) return;
        final kinds = {...arrived};
        arrived.clear();
        await runWaitingApps(
          kinds,
          appCapabilities(
            spaces: () async => services.reserve,
            campus: CampusData(() async => container),
            cookies: () async => services.store.jar,
          ),
        );
      }

      try {
        await body(container, settle);
        return true;
      } finally {
        // 改数据的应用在这个 isolate 里各起了一份。
        MiniAppHosts.stopAll();
        container.dispose();
        services.dispose();
      }
    });
