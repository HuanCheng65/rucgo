/// 到点要做的事（`state/due.dart`）什么时候叫、在哪里做：
///
/// - App 打开、回到前台、任务有变动时，[checkDue] 把到点了的一件件做完；
/// - App 不在时由系统叫醒：平常的走 WorkManager（[dueTask]），准时的走精确闹钟（[dueMain]）。
///   到点了的一件件做完，再约下一次。取数的那次叫醒也顺便做，见 `worker.dart`。
///
/// 与取学校数据（`refresh.dart`）是两回事：那边登录过期、连不上，不耽误这边。
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:workmanager/workmanager.dart';

import '../agent/tasks/task.dart' show ClassWake;
import '../l10n/l10n.dart';
import '../net/http_client.dart' show SecondFactorRequired, SessionExpired;
import '../plugins/builtin/item_plugin.dart';
import '../plugins/kernel.dart' show Plugin;
import '../reminders/reminder_plan.dart' show OpenRemi, OpenTask;
import '../reminders/reminder_scheduler.dart' show notificationL10n;
import '../state/conversations.dart' show conversationsProvider;
import '../state/dependencies.dart';
import '../state/due.dart';
import '../services.dart' show openPreferences;
import '../state/portal.dart' show scheduleOutlookProvider;
import '../state/settings.dart' show SettingKeys;
import '../state/sources.dart' show freshOf;
import '../state/tasks.dart';
import '../state/triggers.dart';
import '../widgets/widget_snapshot.dart';
import 'exact_alarm.dart';
import 'foreground.dart';
import 'isolate_lock.dart';
import 'refresh.dart' show taskOutlet;
import 'refresh_log.dart';
import 'worker.dart' show inBackground;

/// WorkManager 里的任务名。
const dueTask = 'due';

/// 准时的要办了：正在取数的见到它就让开，不必等它取完。
const _exactPort = 'rucgo.due.exact';
bool get exactWaiting => IsolateNameServer.lookupPortByName(_exactPort) != null;

/// 自带的几个来源，一个一个插件，编号是 `background.` 加上名字。
final builtinDueSources = [
  DueSource('tasks', look: (c) async {
    // 没有进行中的任务就什么也不碰：不取通知口子、站点目录与取数接口。
    if (!(await c.read(taskStoreProvider).all()).any((t) => t.active)) return (due: const <DueWork>[], later: const <DueWake>[]);
    final scheduler = c.read(reminderSchedulerProvider);
    return lookTasks(c, outlet: taskOutlet(c, scheduler), l10n: scheduler.l10n);
  }),
  DueSource('triggers', look: (c) => lookTriggers(c, l10n: () => c.read(reminderSchedulerProvider).l10n)),
];

List<Plugin> duePlugins() => itemPlugins('background.', dueSources, builtinDueSources);

// ---------------------------------------------------------------------------
// 约下一次
// ---------------------------------------------------------------------------

/// 向系统约下一次。[l10n] 给通知上的字用。
typedef DueSchedule = Future<void> Function(DueNext next, L10n l10n);

final dueScheduleProvider = Provider<DueSchedule>(
  (ref) => (next, l10n) => scheduleDue(next, l10n, ref.read(exactAlarmProvider)),
  name: 'dueSchedule',
);

/// 准时的另约一次平常的叫醒垫后：闹钟被系统清掉、服务没起来时由它补上。
Future<void> scheduleDue(DueNext next, L10n l10n, ExactAlarm alarm) async {
  try {
    await _setExact(next.exact, l10n, alarm);
  } finally {
    // 闹钟没设成，平常的叫醒也要约上。
    if (next.at case final at?) await _wake(at.add(at == next.exact?.at ? const Duration(minutes: 1) : Duration.zero));
  }
}

Future<void> _setExact(DueWake? exact, L10n l10n, ExactAlarm alarm) async {
  if (exact != null) {
    final id = exact.key.split('/');
    await alarm.set(
      exact.at,
      title: l10n.dueWorking(exact.name),
      stop: l10n.assistantStop,
      target: (id.first == 'tasks' ? OpenTask(id.last) : const OpenRemi()).encode(),
    );
  } else {
    await alarm.cancel();
  }
}

/// 平常的叫醒。不是精确的：系统静置时会推到下一个维护窗口，晚几分钟到几十分钟都可能。
Future<void> _wake(DateTime at, {ExistingWorkPolicy policy = ExistingWorkPolicy.replace}) {
  final wait = at.difference(DateTime.now());
  return Workmanager().registerOneOffTask(
    'due-wake',
    dueTask,
    initialDelay: wait.isNegative ? Duration.zero : wait,
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: policy,
  );
}

/// 出了没预料到的错以后，隔多久再看有没有要做的。
const _afterError = Duration(minutes: 30);

/// 出了错、算不出下一次时，保证还有一次叫醒。已经约着、正在跑的不动。
Future<void> ensureDueWake() => _wake(DateTime.now().add(_afterError), policy: ExistingWorkPolicy.keep);

/// App 开着时重新约下一次。有人正在做就不约：做完的那一方会重新算，这时约会把它正占着的那次叫醒撤掉。
Future<void> rescheduleDue(ProviderContainer c) async {
  if (ForegroundJobs.busy || dueRunning || await isolateLockHeld(dueLock)) return;
  await c.read(dueScheduleProvider)(await nextDue(c), c.read(reminderSchedulerProvider).l10n);
}

/// 正在做的时候用户离开了 App：让系统叫醒一次后台，它把活交回给 App、等做完，这段时间进程不会被冻住。
Future<void> keepDueAlive() async {
  if (!dueRunning) return;
  await Workmanager().registerOneOffTask('due-keep', dueTask, existingWorkPolicy: ExistingWorkPolicy.keep);
}

// ---------------------------------------------------------------------------
// App 开着
// ---------------------------------------------------------------------------

/// 把到点了的一件件做完，再约下一次。[again] 见 [runDue]。
Future<void> checkDue(ProviderContainer c, {DateTime? again}) async {
  var reloaded = false;
  try {
    while (true) {
      final started = DateTime.now();
      final run = await runDue(c, awake: true, again: again);
      if (run.end != DueEnd.idle) await _write('due', started, run, inApp: true);
      reloaded |= run.reloaded;
      if (run.end == DueEnd.idle) break;
    }
  } on TimeoutException {
    // 后台的那一遍还没做完。它做完会约下一次。
  }
  // 后台放进对话的那条，开着的页面还不知道。
  if (reloaded) await c.read(conversationsProvider).sync();
  await rescheduleDue(c);
}

/// 后台交过来的一件。约下一次由后台做：它自己正占着那次叫醒。
Future<Map<String, Object?>> dueInApp(ProviderContainer c, {bool onlyExact = false}) async {
  final run = await runDue(c, awake: true, onlyExact: onlyExact);
  if (run.reloaded) await c.read(conversationsProvider).sync();
  return _encode(run, await nextDue(c));
}

Future<Map<String, Object?>> stopDueInApp(ProviderContainer c) async {
  stopTasks(c);
  return const {};
}

// ---------------------------------------------------------------------------
// App 不在
// ---------------------------------------------------------------------------

/// WorkManager 一次最多十分钟，留一点收尾。
const _jobLimit = Duration(minutes: 9);

/// 一次叫醒里过了这么久就不再开始下一件：一件可能要做几分钟，超过十分钟会被系统停掉。
const _startWithin = Duration(minutes: 3);

/// WorkManager 叫醒的一次。[woken] 是这次叫醒从什么时候开始的，前面可能已经做过别的。[online] 见 [runDue]。
Future<void> runDueJob({DateTime? woken, bool online = true}) {
  final from = woken ?? DateTime.now();
  return _runJob('due', within: _jobLimit - DateTime.now().difference(from), woken: from, online: online);
}

/// 做完 [run] 要不要接着做下一件：它也到点了，时间还够。
bool _goesOn(DueRun run, DueNext next, DateTime woken) {
  final now = DateTime.now();
  return run.end != DueEnd.idle && !(next.at?.isAfter(now) ?? true) && now.difference(woken) < _startWithin;
}

/// 精确闹钟叫醒的一次：由原生的 DueService 起，做完它才停。
@pragma('vm:entry-point')
Future<void> dueMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  const service = MethodChannel('rucgo/due_service');
  final flag = ReceivePort();
  IsolateNameServer.removePortNameMapping(_exactPort);
  IsolateNameServer.registerPortWithName(flag.sendPort, _exactPort);
  service.setMethodCallHandler((call) async {
    if (call.method != 'stop') return;
    // 自己在做的停下；交给 App 的让它停。
    final own = _own;
    own == null ? await handOff('due.stop', within: const Duration(seconds: 5)) : stopTasks(own);
  });
  try {
    // 没办成的一分钟后再试，服务一直开着：静置时精确闹钟约九分钟才肯响一次。
    while (true) {
      final next = await _runJob('exact', within: const Duration(minutes: 30));
      final at = next?.exact?.at;
      if (at == null) break;
      final wait = at.difference(DateTime.now());
      if (wait > const Duration(minutes: 2)) break;
      if (!wait.isNegative) await Future<void>.delayed(wait);
    }
  } finally {
    IsolateNameServer.removePortNameMapping(_exactPort);
    flag.close();
    await service.invokeMethod<void>('done');
  }
}

ProviderContainer? _own;

/// [woken] 给了的，到点了的都做；没给只做一件。
Future<DueNext?> _runJob(String job, {required Duration within, DateTime? woken, bool online = true}) async {
  var started = DateTime.now();
  final until = started.add(within);
  DueNext? next;
  var retry = const Duration(minutes: 5);
  var handed = await handOff(job, within: within);
  while (handed != null) {
    if (!handed.done || handed.result['error'] != null) {
      next = null;
      await _write(job, started, DueRun(DueEnd.failed, error: handed.result['error'] ?? '没有做完'), inApp: true);
      break;
    }
    final (run, after) = _decode(handed.result);
    next = after;
    if (run.end != DueEnd.idle) await _write(job, started, run, inApp: true);
    if (woken == null || !_goesOn(run, after, woken)) break;
    started = DateTime.now();
    final again = await handOff(job, within: until.difference(started));
    // App 刚关上：剩下的下次叫醒再做。
    if (again == null) break;
    handed = again;
  }
  if (handed == null) {
    try {
      final open = await inBackground((c, settle) async {
        _own = c;
        try {
          next = await _runOwn(c, settle, job, woken: woken, online: online);
        } finally {
          _own = null;
        }
      });
      // 没登录：没有要做的，登录以后 App 会再约。
      if (!open) return null;
    } on TimeoutException catch (error) {
      // 别的后台任务占着登录信息。
      await _write(job, started, DueRun(DueEnd.failed, error: error));
    } on Object catch (error) {
      // 没预料到的错误：记下原文，下一次照样要约，不然到点的事再没有人叫。
      next = null;
      retry = _afterError;
      await _write(job, started, DueRun(DueEnd.failed, error: error));
    }
  }
  // 放到最后才约：这一次可能正是上一个叫醒，同名替换会连正在跑的这一个一起撤掉。
  if (next case final next?) {
    await scheduleDue(next, await _l10n(), const PlatformExactAlarm());
  } else {
    // 不知道下一次什么时候：过一会儿再看，约好的闹钟不动。
    await _wake(DateTime.now().add(retry));
  }
  return next;
}

Future<L10n> _l10n() async => notificationL10n(switch ((await openPreferences()).getString(SettingKeys.locale)) {
  final code? => Locale(code),
  null => null,
});

/// 取完数，用同一份容器把到点了的做完，返回下一次什么时候。
Future<DueNext> runDueAfterRefresh(ProviderContainer c, Future<void> Function() settle, DateTime woken) =>
    _runOwn(c, settle, 'due', woken: woken);

Future<DueNext> _runOwn(ProviderContainer c, Future<void> Function() settle, String job, {DateTime? woken, bool online = true}) async {
  final missing = await _classesFirst(c);
  late DueNext next;
  while (true) {
    final started = DateTime.now();
    final run = await runDue(c, onlyExact: job == 'exact', online: online);
    if ([run.error, missing].whereType<SessionExpired>().firstOrNull case final expired?) {
      await c.read(reminderSchedulerProvider).noticeSignIn(secondFactor: expired is SecondFactorRequired);
      await WidgetSnapshot.markSignInNeeded();
    }
    await settle();
    if (run.end != DueEnd.idle) await _write(job, started, run);
    next = await nextDue(c);
    // App 打开了，或准时的要办了：剩下的让出来。
    if (woken == null || appOpen || exactWaiting || !_goesOn(run, next, woken)) break;
  }
  // 没有课表，不知道相对课表的什么时候到点。
  if (missing == null || missing is SessionExpired) return next;
  final soon = DateTime.now().add(const Duration(minutes: 10));
  return (at: next.at?.isBefore(soon) ?? false ? next.at : soon, exact: next.exact);
}

/// 相对课表的任务要先有课表，才知道到没到点。取不到返回原因。别的任务用课表判断是不是在上课，
/// 取不到就算了。
Future<Object?> _classesFirst(ProviderContainer c) async {
  final tasks = [for (final t in await c.read(taskStoreProvider).all()) if (t.active) t];
  if (tasks.isEmpty) return null;
  try {
    await freshOf(c, scheduleOutlookProvider);
    return null;
  } on Object catch (error) {
    return tasks.any((t) => !t.isReminder && t.wakes.any((w) => w is ClassWake)) ? error : null;
  }
}

Future<void> _write(String job, DateTime started, DueRun run, {bool inApp = false}) => backgroundLog.add(BackgroundRun(
  started,
  job,
  run.end.name,
  what: run.name,
  took: DateTime.now().difference(started),
  inApp: inApp,
  error: run.error?.toString(),
));

/// 在两个 isolate 之间传的样子：只能是数、字与它们的表。
Map<String, Object?> _encode(DueRun run, DueNext next) => {
  'end': run.end.name,
  'name': run.name,
  'cause': run.error?.toString(),
  'next': next.at?.millisecondsSinceEpoch,
  if (next.exact case final e?) 'exact': {'at': e.at.millisecondsSinceEpoch, 'key': e.key, 'name': e.name},
};

(DueRun, DueNext) _decode(Map<String, Object?> m) {
  DateTime at(Object? ms) => DateTime.fromMillisecondsSinceEpoch(ms! as int);
  final exact = m['exact'] as Map?;
  return (
    DueRun(DueEnd.values.byName(m['end']! as String), name: m['name'] as String?, error: m['cause']),
    (
      at: m['next'] == null ? null : at(m['next']),
      exact: exact == null ? null : (at: at(exact['at']), exact: true, key: exact['key'] as String, name: exact['name'] as String),
    ),
  );
}
