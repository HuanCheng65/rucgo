/// 后台取数：每两小时由系统的 WorkManager 唤起一次，取余额、电量、成绩与日程，排
/// 提醒、刷新桌面小组件。
///
/// **同一时刻只有一方在写 Cookie 罐与设置。**两边各在自己的 isolate 里有一份罐子与
/// 设置的内存副本，PersistCookieJar 写盘是整表重写，两边同时写，后写的会把先写的
/// 盖掉。所以 App 开着（界面的 isolate 还在，哪怕退到了后台）时，后台不自己取，
/// 把这一次交给界面那边的容器去取，见 [ForegroundRefresh]。
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../reminders/reminder_observer.dart';
import '../services.dart';
import '../state/dependencies.dart';
import '../state/settings.dart';
import '../widgets/widget_snapshot.dart';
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
  await Workmanager().registerPeriodicTask(
    _task,
    _task,
    frequency: const Duration(hours: 2),
    constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
  );
}

@pragma('vm:entry-point')
void backgroundDispatcher() {
  Workmanager().executeTask((task, _) async {
    if (task != _task) throw ArgumentError('不认识的后台任务：$task');
    DartPluginRegistrant.ensureInitialized();
    final preferences = await openPreferences();
    final outcome = await _run(preferences);
    // 交给前台的那次由前台自己记。
    if (outcome != RefreshOutcome.handedOff) {
      await RefreshRecord(DateTime.now(), outcome).write(preferences);
    }
    return true;
  });
}

Future<RefreshOutcome> _run(SharedPreferencesWithCache preferences) async {
  // 0–6 点不取：这时发出的通知只会把人吵醒，而早上第一节课的提醒前一晚已经排好。
  if (DateTime.now().hour < 6) return RefreshOutcome.night;
  if (await ForegroundRefresh.handOff()) return RefreshOutcome.handedOff;

  final userAgent = preferences.getString(SettingKeys.userAgent);
  if (userAgent == null) return RefreshOutcome.noUserAgent;
  final services = await AppServices.open(
      preferences: preferences, userAgent: userAgent, webView: false);
  if (!await services.portal.hasAccount()) return RefreshOutcome.signedOut;

  // 观察者排提醒、写小组件的那些活在微任务里，取数返回时可能还没做完；isolate 一
  // 结束它们就没了。收集起来，等全部做完再返回。出错由这里接，记进调试页。
  final jobs = <Future<void>>[];
  final container = ProviderContainer(
    retry: (_, _) => null,
    observers: [
      ReminderObserver(services.reminders, track: jobs.add),
      WidgetSnapshotObserver(track: jobs.add),
    ],
    overrides: services.overrides,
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
    return outcome;
  } catch (e) {
    // 没预料到的错误：记下原文给调试页，再照原样抛给 WorkManager（它记为失败）。
    await RefreshRecord(DateTime.now(), RefreshOutcome.failed, '$e').write(preferences);
    rethrow;
  } finally {
    container.dispose();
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

  static ForegroundRefresh start(ProviderContainer Function() container) {
    final port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_foregroundPort);
    IsolateNameServer.registerPortWithName(port.sendPort, _foregroundPort);
    final sub = port.listen((message) {
      if (message is! SendPort) throw ArgumentError('前台刷新收到了不认识的消息：$message');
      // 先回话，后台好就此结束；取数在这边慢慢做。
      message.send(true);
      unawaited(_refresh(container()));
    });
    return ForegroundRefresh._(port, sub);
  }

  static Future<void> _refresh(ProviderContainer container) async {
    final preferences = container.read(preferencesProvider);
    try {
      // 取到一半 App 被打开了：界面那边从磁盘读的罐子与设置，这边再写就会互相盖掉。
    // 让出来，下一次由界面接手。
    final outcome = await refreshAll(container,
        yieldTo: () => IsolateNameServer.lookupPortByName(_foregroundPort) != null);
      await RefreshRecord(DateTime.now(), outcome).write(preferences);
    } catch (e) {
      await RefreshRecord(DateTime.now(), RefreshOutcome.failed, '$e').write(preferences);
      rethrow;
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

  /// 后台这一侧：界面在就交过去，返回 true。
  static Future<bool> handOff() async {
    final foreground = IsolateNameServer.lookupPortByName(_foregroundPort);
    if (foreground == null) return false;
    final reply = ReceivePort();
    try {
      foreground.send(reply.sendPort);
      await reply.first.timeout(_answerWithin);
      return true;
    } on TimeoutException {
      // 名册上是一个已经没人收的端口，见 [_answerWithin]。
      IsolateNameServer.removePortNameMapping(_foregroundPort);
      return false;
    } finally {
      reply.close();
    }
  }
}
