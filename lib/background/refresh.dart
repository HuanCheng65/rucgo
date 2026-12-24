/// 一次「把提醒与小组件要的数据都取一遍」。
///
/// 后台每两小时跑一次（见 `worker.dart`）；那时 App 开着的话，交给前台的容器跑同一
/// 段。取数只是重取那几个 provider：排提醒、写小组件仍由容器上的两个观察者在取到
/// 数据时做，与在页面上取到时一模一样。前台冷启动时另有轻量的一遍，见 [warmUp]。
///
/// 与页面用同一套新鲜度（`state/sources.dart`）：前台刚取过、没过期的不重取，正在取
/// 的等它取完。后台的容器每次都是新的，什么都没取过，照样全取。
library;

import 'dart:async';
import 'dart:developer' show log;

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/library.dart';
import '../agent/agents.dart' show AgentMessage;
import '../agent/tasks/task.dart' show ClassWake, EventWake;
import '../agent/tasks/task_runner.dart' show PressedStep;
import '../auth/topology.dart';
import '../events/arrivals.dart';
import '../events/event_log.dart';
import '../net/http_client.dart';
import '../reminders/reminder_plan.dart' show HomeworkNotice;
import '../reminders/reminder_scheduler.dart';
import '../plugins/builtin/item_plugin.dart';
import '../plugins/kernel.dart';
import '../state/plugins.dart' show pluginKernelProvider;
import '../state/reminders.dart' show reminderPluginsProvider;
import '../state/academic.dart';
import '../state/agenda.dart';
import '../state/app_agenda.dart';
import '../state/booking.dart';
import '../state/dependencies.dart';
import '../state/grade_watch.dart';
import '../state/graduate.dart';
import '../state/hall.dart';
import '../state/model_usage.dart' show remindOfUsage;
import '../state/identity.dart';
import '../state/obe.dart';
import '../state/obe_book.dart';
import '../state/obe_news.dart';
import '../state/portal.dart';
import '../state/repair.dart';
import '../state/smartcard.dart';
import '../state/tasks.dart';
import '../state/plugins.dart' show serviceRevisionProvider;
import '../state/triggers.dart';
import '../plugins/triggers.dart' show agentTriggers;
import '../state/sources.dart';
import '../systems/portal/identity.dart';
import '../systems/smartcard/smartcard.dart' show TradeKind;
import '../widgets/widget_snapshot.dart';
import 'refresh_log.dart';
import 'worker.dart' show scheduleTaskWake, scheduleTriggerWake;

/// 冷启动首帧之后的轻量一遍：只取「今天」页的「此刻」替没放的磁贴说话要用的源（日程、
/// 余额、电量、预约、办事大厅申请）。新鲜的、正在取的不另发请求。考试、成绩、报修
/// 留给后台那一遍 [refreshAll]。
///
/// 各源并行、互不等待，也不汇总结果：取到的、失败的都留在各自的 provider 里，用到
/// 它的地方照常显示数据或错误。这一遍只负责让它们开始取，所以这里不再接住错误。
void warmUp(ProviderContainer c) {
  for (final provider in <FutureProvider<Object?>>[
    scheduleOutlookProvider,
    cardAccountProvider,
    dormPowerProvider,
    myReservationsProvider,
  ]) {
    freshOf(c, provider).ignore();
  }
  // 本机的日程与待办：改了就重排提醒、重写小组件、同步系统日历。
  keepStoredAgenda(c).ignore();
  // 迷你应用列的变了，也跟着变。
  keepAppAgenda(c);
  // 打开 App 时查一遍自动任务（说明：打开 App 时也会检查）。登录态没了是预料之中的：
  // 前台别处会提示重新登录，任务下一遍再查。别的错交给 Zone 的错误处理。
  unawaited(runTaskBatch(c).catchError((Object _) {}, test: (e) => e is SessionExpired));
  // 插件登记的到点要做的事：错过的现在补；插件开了、关了再看一遍，排好下一次叫醒。
  void triggers() => unawaited(runTriggerBatch(c).catchError((Object _) {}, test: (e) => e is SessionExpired));
  triggers();
  c.listen(serviceRevisionProvider(agentTriggers), (_, _) => triggers());
  // 「此刻」看申请有没有新结果时只看不写，起点在这里记：没放「我的申请」磁贴、也没
  // 打开过那一页的人，第一次取到时就把现在的样子当起点。
  freshOf(c, hallApplicationsProvider)
      .then((applications) => c.read(hallSourceProvider).start(applications, hallSeenCursor))
      .ignore();
}

/// 后台取一遍里的一步。
class RefreshStep {
  const RefreshStep(this.id, {required this.batch, required this.run, this.applies});

  final String id;

  /// 第几批。同一批的互不依赖，一起取；每批之前问一次要不要让给前台。
  final int batch;
  final Future<void> Function(ProviderContainer c) run;

  /// 这个身份、这一处（前台、后台）要不要做。没有就都做。
  final bool Function(ProviderContainer c, StudyLevel? level)? applies;
}

String _stepId(RefreshStep step) => step.id;

/// 后台每次要做的几步，一步一个插件，编号是 `background.` 加上名字。应用的定时是 every()，不在这里。
const refreshSteps = ListMethod<void, RefreshStep>(
  'background.refresh@1',
  id: _stepId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

List<Plugin> refreshPlugins() => itemPlugins('background.', refreshSteps, builtinRefreshSteps);

Future<void> _allowClosed(Future<Object?> Function() fn) async {
  try {
    await fn();
  } on SystemClosed {
    // 校园卡每日维护时段暂停办理：不算异常，跳过这一项继续取其余系统。
  }
}

final builtinRefreshSteps = [
  // 日程：上课提醒与课程小组件。
  RefreshStep('schedule', batch: 1, run: (c) => freshOf(c, scheduleOutlookProvider)),
  // 余额、电量：阈值提醒与校园卡小组件。
  RefreshStep('card', batch: 2, run: (c) => _allowClosed(() => freshOf(c, cardAccountProvider))),
  RefreshStep('power', batch: 2, run: (c) => _allowClosed(() => freshOf(c, dormPowerProvider))),
  // 有应用或自动任务等着新流水、新通知时，多取这两样（比出事件见 EventObserver）。
  RefreshStep('events', batch: 2, run: (c) => _allowClosed(() => _eventSources(c))),
  // 新成绩。本科成绩的凭据在 WebView 的本地存储里，后台取不到，只有研究生的。
  RefreshStep('grades', batch: 3, applies: (_, level) => level == StudyLevel.graduate, run: _grades),
  // 办事大厅的申请：状态变了就告诉一声。
  RefreshStep('applications', batch: 3, run: _applications),
  RefreshStep('bookings', batch: 3, run: (c) async {
    try {
      await freshOf(c, myReservationsProvider);
    } on AccessDenied {
      // 校友身份进不了预约系统，也就没有预约要提醒、要显示。
    }
  }),
  // 考试安排：考试提醒。只在前台取（教务凭据在 WebView 本地存储里）。
  RefreshStep(
    'exams',
    batch: 4,
    applies: (c, level) => level == StudyLevel.undergraduate && c.read(sessionManagerProvider).webView,
    run: (c) async {
      try {
        await freshOf(c, examsProvider);
      } on SessionExpired catch (e) {
        if (e.system != undergraduateSystem) rethrow;
      }
    },
  ),
  // 在借的书：到期提醒。只对用过图书馆的人取。登录要走一遍网页，在后台办不到，等下次打开 App。
  RefreshStep(
    'library',
    batch: 4,
    applies: (c, _) => c.read(libraryUsedProvider),
    run: (c) async {
      try {
        await freshOf(c, libraryLoansProvider);
      } on SessionExpired catch (e) {
        if (e.system != librarySystem) rethrow;
      }
    },
  ),
  // 报修：办结、退回时告诉一声。没有在办的就不取，除非有应用或自动任务等着报修的变化。
  const RefreshStep('repairs', batch: 4, run: _repairs),
  // 自动任务：各自的检查、办理与通知。
  const RefreshStep('tasks', batch: 5, run: runTaskBatch),
  // 插件登记的到点要做的事（简报、后台检查）。
  const RefreshStep('triggers', batch: 6, run: runTriggerBatch),
];

/// 取一遍。会话失效、要二次验证、连不上这三种是预料之中的，各自收在这里、返回结果；
/// 别的错照原样抛出，由调用方记下。
///
/// [yieldTo] 在每一步之前问一次：返回 true 就停下、返回 [RefreshOutcome.yielded]。
Future<RefreshOutcome> refreshAll(ProviderContainer c, {bool Function()? yieldTo}) async {
  final outcome = await _refreshSchool(c, yieldTo: yieldTo);
  // OBE 有自己的账号，学校那边要重新登录时照样查。
  final skip = outcome == RefreshOutcome.yielded || outcome == RefreshOutcome.offline || (yieldTo?.call() ?? false);
  if (!skip) await watchObe(c);
  // 记账时当场看过一次；那时没有通知权限、后台进程先没了的在这里补。
  await remindOfUsage(c);
  return outcome;
}

Future<RefreshOutcome> _refreshSchool(ProviderContainer c, {bool Function()? yieldTo}) async {
  c.read(reminderPluginsProvider);
  final scheduler = c.read(reminderSchedulerProvider);
  // 本机的日程与待办不联网，先排：提醒只排到一个月后，要跟着日子往后续。
  if (c.read(storedAgendaProvider.exists)) {
    c.invalidate(storedAgendaProvider);
  } else {
    await keepStoredAgenda(c);
  }
  await c.read(appAgendaProvider.notifier).refresh();
  try {
    final level = (await c.read(accountProvider.future)).current.level;
    // 按依赖与让出点分成若干批：批内互相独立的数据源并发拉取，缩短移动网络无线电与
    // 后台 WakeLock 保持时长；每批前均询问 yieldTo，App 打开时立刻让给前台。
    Future<void> runBatch(List<Future<void> Function()> batch) async {
      if (batch.length == 1) {
        await batch.single();
        return;
      }
      // Future.wait 并发执行；若有异常，按第一个非并发包装的原始异常向外抛，保持
      // SecondFactorRequired / SessionExpired / isOffline 判别语义不变。
      final results = await Future.wait<Object?>([
        for (final fn in batch) fn().then<Object?>((_) => null, onError: (Object e, StackTrace st) => (e, st)),
      ]);
      for (final r in results) {
        if (r case (final Object error, final StackTrace stack)) {
          Error.throwWithStackTrace(error, stack);
        }
      }
    }

    final steps = [
      for (final step in c.read(pluginKernelProvider).get(refreshSteps, null))
        if (step.applies?.call(c, level) ?? true) step,
    ];
    // 登记的先后不保证按批排好。
    final batches = [
      for (final n in {for (final s in steps) s.batch}.toList()..sort())
        [for (final s in steps) if (s.batch == n) () => s.run(c)],
    ];
    for (final batch in batches) {
      if (yieldTo?.call() ?? false) return RefreshOutcome.yielded;
      await runBatch(batch);
    }
  } on SecondFactorRequired {
    await scheduler.noticeSignIn(secondFactor: true);
    await WidgetSnapshot.markSignInNeeded();
    return RefreshOutcome.verificationNeeded;
  } on SessionExpired {
    await scheduler.noticeSignIn(secondFactor: false);
    await WidgetSnapshot.markSignInNeeded();
    return RefreshOutcome.signInNeeded;
  } on DioException catch (e) {
    if (!isOffline(e)) rethrow;
    return RefreshOutcome.offline;
  }
  await scheduler.signedIn();
  return RefreshOutcome.done;
}

/// 为事件多取的几样：流水只在卡上「最后一笔」的时刻变了才取本月的；通知取「今天」页
/// 那几条。没人等就都不取。
Future<void> _eventSources(ProviderContainer c) async {
  final demand = await eventDemand(c);
  if (demand.contains(EventKinds.cardTrade)) {
    final account = await freshOf(c, cardAccountProvider);
    final last = account.lastTradeAt?.toIso8601String();
    if (last != null && last != await appEventLog.mark(_lastTradeMark)) {
      await freshOf(c, monthTradesProvider((thisMonth(), TradeKind.all)));
      await appEventLog.setMark(_lastTradeMark, last);
    }
  }
  if (demand.contains(EventKinds.notice)) await freshOf(c, noticePreviewProvider);
}

const _lastTradeMark = 'card.lastTradeAt';

/// OBE 上有没有新作业、新课件、改了的截止，有就通知。没登录 OBE 的什么也不碰。
///
/// 查不了就算了，不打扰：在校外要二次验证、密码改了、平台连不上，打开「我的课程」时页面上会
/// 说，那时再补上。掉线只自动登录一次，被拒了就记下来不再试（见 `ObeClient`）。
Future<void> watchObe(ProviderContainer c) async {
  try {
    final account = await c.read(obeAccountProvider.future);
    if (account == null || account.expired) return;
    // 归到哪门课要用存着的课表。
    await c.read(storedTermProvider.future).then<void>((_) {}, onError: (_) {});
    final works = c.listen(obeWorksProvider, (_, _) {});
    try {
      await freshOf(c, obeContentProvider);
      await c.read(obeBookProvider.future);
      final matched = c.read(obeMatchedProvider).requireValue;
      final book = c.read(obeBookProvider.notifier);
      // 排在这一遍取到的作业存下来之后，拿到的是最新的一份。
      await book.edit((book) => book);
      final now = DateTime.now();
      final news = obeNews(matched, works.read().requireValue, c.read(obeBookProvider).requireValue.told, now);
      final scheduler = c.read(reminderSchedulerProvider);
      HomeworkNotice notice(ObeWork w) =>
          (id: w.id, course: w.course.name, title: w.homework.title, due: w.homework.due);
      final told = [
        await scheduler.notifyHomework([for (final w in news.homeworks) notice(w)], moved: false),
        await scheduler.notifyHomework([for (final w in news.moved) notice(w)], moved: true),
        await scheduler.notifyCourseware([for (final f in news.files) (course: f.course.name, name: f.file.name)]),
      ];
      // 没有通知权限、发不出去就不前移：有了权限之后还该知道。
      if (!told.contains(false)) await book.edit((book) => book.tell(obeSnapshot(matched)));
      // 截止有变的，提醒跟着重排。
      if (c.read(storedAgendaProvider.exists)) c.read(storedAgendaProvider);
    } finally {
      works.close();
    }
  } on Object catch (error, stack) {
    log('没查成 OBE 的新作业', name: 'obe', error: error, stackTrace: stack);
  }
}

/// 与「推送过的」游标比，有新出的就发一条。第一次没有游标，把现在的样子当起点。
Future<void> _grades(ProviderContainer c) async {
  await freshOf(c, gradesProvider);
  final records = await c.read(gradeRecordsProvider.future);
  final source = c.read(gradeSourceProvider);
  final changes = await source.changes(records, gradesNotifiedCursor);
  if (changes.isEmpty) return;
  final courses = {for (final g in changes.all) g.course}.toList();
  // 没有通知权限、发不出去就不前移：有了权限之后还该知道。
  if (await c.read(reminderSchedulerProvider).notifyGrades(courses)) {
    await source.advance(records, gradesNotifiedCursor);
  }
}

/// 与「推送过的」游标比，有了结果的申请发一条。规矩与「我的申请」磁贴相同。
Future<void> _applications(ProviderContainer c) async {
  final applications = await freshOf(c, hallApplicationsProvider);
  final source = c.read(hallSourceProvider);
  final news = worthTelling(await source.changes(applications, hallNotifiedCursor));
  if (news.isEmpty) {
    // 有变化但不值得说（自己刚交的申请），也前移，免得下次又比出来。
    await source.advance(applications, hallNotifiedCursor);
    return;
  }
  final results = [for (final a in news) (name: a.name, status: a.statusText)];
  if (await c.read(reminderSchedulerProvider).notifyApplications(results)) {
    await source.advance(applications, hallNotifiedCursor);
  }
}

/// 与「推送过的」游标比，有了结果的报修发一条。第一次没有游标，把现在的样子当起点。
Future<void> _repairs(ProviderContainer c) async {
  if (!repairPending(c.read(preferencesProvider)) && !(await eventDemand(c)).contains(EventKinds.repair)) return;
  final tickets = await freshOf(c, repairTicketsProvider);
  final source = c.read(repairSourceProvider);
  final news = repairNews(await source.changes(tickets, repairNotifiedCursor));
  if (news.isEmpty) {
    await source.advance(tickets, repairNotifiedCursor);
    return;
  }
  if (await c.read(reminderSchedulerProvider).notifyRepairs(news)) {
    await source.advance(tickets, repairNotifiedCursor);
  }
}

/// 跑一遍自动任务，通知经提醒的通知口子发（自动任务的渠道）。
Future<void> runTaskBatch(ProviderContainer c) async {
  // 没有进行中的任务就什么也不碰：不取通知口子、站点目录与取数接口。
  if (!(await c.read(taskStoreProvider).all()).any((t) => t.active)) return;
  final scheduler = c.read(reminderSchedulerProvider);
  return runTasks(c, outlet: _taskOutlet(c, scheduler), l10n: scheduler.l10n);
}

/// 看一遍插件登记的到点要做的事，见 [runTriggers]。
Future<void> runTriggerBatch(ProviderContainer c) =>
    runTriggers(c, wakeAt: c.read(triggerWakeProvider), l10n: () => c.read(reminderSchedulerProvider).l10n);

/// 有新事件了：等这几类事件的自动任务各跑一次。没有这样的任务就什么也不碰。
Future<void> runEventTaskBatch(ProviderContainer c, Set<String> kinds) async {
  final tasks = await c.read(taskStoreProvider).all();
  if (!tasks.any((t) => t.active && t.wakes.any((w) => w is EventWake && kinds.contains(w.event)))) return;
  final scheduler = c.read(reminderSchedulerProvider);
  return runEventTasks(c, kinds, outlet: _taskOutlet(c, scheduler), l10n: scheduler.l10n)
      .catchError((Object _) {}, test: (e) => e is SessionExpired);
}

/// 日程取到了：相对课表的任务按新课表重排，到点了的补跑。没有这样的任务就什么也不碰。
Future<void> planClassTaskBatch(ProviderContainer c) async {
  if (!(await c.read(taskStoreProvider).all()).any((t) => t.active && t.wakes.any((w) => w is ClassWake))) return;
  final scheduler = c.read(reminderSchedulerProvider);
  // 到点的会去查、去办，登录态可能没了：与打开 App 时那一遍一样，前台别处会提示重新
  // 登录，后台那一遍随后的 runTaskBatch 会照常报出来。
  return planClassTasks(c, outlet: _taskOutlet(c, scheduler), l10n: scheduler.l10n)
      .catchError((Object _) {}, test: (e) => e is SessionExpired);
}

/// 设置 › 通知里开了自动任务、改了「上课期间不通知」：任务通知按现在的设置重排。
Future<void> planTaskNoticeBatch(ProviderContainer c) async {
  final scheduler = c.read(reminderSchedulerProvider);
  // 相对课表的到点要查、要办的会在这里补跑，登录态可能没了，同 [planClassTaskBatch]。
  return planTaskNotices(c, outlet: _taskOutlet(c, scheduler), l10n: scheduler.l10n)
      .catchError((Object _) {}, test: (e) => e is SessionExpired);
}

/// 到点叫醒一遍后台。前台直接登记；后台那一遍换成记下、跑完再登记（见 `worker.dart`）。
final taskWakeProvider = Provider<Future<void> Function(DateTime at)>((ref) => scheduleTaskWake, name: 'taskWake');

/// 同 [taskWakeProvider]，给插件登记的事。两边各排各的，谁也不盖掉谁。
final triggerWakeProvider = Provider<Future<void> Function(DateTime at)>((ref) => scheduleTriggerWake, name: 'triggerWake');

/// App 此刻在屏幕上：用户看得到，不用再通知。
bool appVisible() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

/// 主对话给任务 [id] 发了一条消息：接着它自己的对话办。[onSeen] 在它看到以后调。
Future<void> tellTaskFromChat(ProviderContainer c, String id, AgentMessage message, {PressedStep? pressed, void Function()? onSeen}) {
  final scheduler = c.read(reminderSchedulerProvider);
  return tellTask(c, id, message, pressed: pressed, onSeen: onSeen, outlet: _taskOutlet(c, scheduler), l10n: scheduler.l10n);
}

TaskOutlet _taskOutlet(ProviderContainer c, ReminderScheduler scheduler) => TaskOutlet(
      // 设置 › 通知里关了自动任务：任务照跑、照记进任务对话，只是不发通知。
      notify: (n) async {
        if (!scheduler.settings.tasksOn) return;
        if (n.waited && appVisible()) return;
        await scheduler.port.showTask(
          id: n.id ?? taskNoticeId(n.task.id),
          taskId: n.task.id,
          title: n.title,
          body: n.body,
          undoable: n.undoable,
          at: n.at,
          l10n: scheduler.l10n,
          inChat: n.inChat,
        );
      },
      pendingNotices: scheduler.port.pendingIds,
      cancelNotice: scheduler.port.cancel,
      wakeAt: c.read(taskWakeProvider),
    );
