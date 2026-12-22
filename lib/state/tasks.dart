/// 自动任务：存哪、设置（每日后台模型调用上限）、怎么跑。「上课期间不通知」与任务通知的
/// 开关在提醒的设置里（设置 › 通知）。
///
/// 前台打开 App 时与后台每两小时各跑一遍（见 `background/refresh.dart`），两边用同一
/// 段 [runTasks]。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../events/event_log.dart';
import '../agent/agent_loop.dart';
import '../agent/agent_session.dart';
import '../agent/authorization.dart';
import '../agent/campus/directory.dart';
import '../agent/chat.dart';
import '../agent/citations.dart';
import '../agent/context_budget.dart';
import '../agent/followups.dart';
import '../agent/intent_check.dart';
import '../agent/llm_client.dart';
import '../agent/prompt.dart';
import '../agent/results.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tasks/task_runner.dart';
import '../agent/tasks/task_store.dart';
import '../agent/code_mode.dart' show loadCodeRuntime;
import '../agent/workspace.dart';
import '../miniapp/user_apps.dart';
import '../agent/tool.dart';
import '../plugins/agent_services.dart';
import '../plugins/kernel.dart' show Kernel;
import '../agent/tools/format.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart' show SessionExpired;
import '../reminders/reminder_plan.dart' show classEndAt, classSpans, scheduleClassCategory;
// 过程行每一步的字与助手主对话同一处取（后台记下的过程与前台一样）。
import '../ui/assistant/assistant_labels.dart' show authNote, stepDone;
import 'assistant.dart';
import 'authorization.dart' show authLogProvider, authStoreProvider;
import 'hall_history.dart';
import 'capabilities.dart' show capabilityRegistryProvider, miniAppSource;
import 'places.dart';
import 'dependencies.dart';
import 'portal.dart';

/// 存在设置里的几项。
abstract final class TaskKeys {
  static const budget = 'tasks.budget';

  /// 今天用了几次：存成「2026-12-02 3」。
  static const used = 'tasks.used';

  /// 哪一天通知过额度用完：存成「2026-12-02」。
  static const budgetNoticed = 'tasks.budgetNoticed';

  static const all = {budget, used, budgetNoticed};
}

/// 每日后台模型调用上限的默认值。
const defaultTaskBudget = 20;

/// 可选的几档上限。
const taskBudgets = [5, 10, 20, 50];

/// 自动任务存在哪，在 `AppServices` 里按应用数据目录给。测试里换成内存里的。
final taskStoreProvider = Provider<TaskStore>(
  (ref) => throw UnimplementedError('taskStoreProvider 要在 AppServices 里给'),
  name: 'taskStore',
);

/// 全部任务，自动任务页与任务对话用。改了任务的地方作废它。
final tasksProvider = FutureProvider.autoDispose<List<AgentTask>>(
  (ref) => ref.watch(taskStoreProvider).all(),
  name: 'tasks',
);

/// 自动任务页的设置。
class TaskSettings {
  const TaskSettings({required this.budget, required this.usedToday});

  final int budget;
  final int usedToday;
}

final taskSettingsProvider = NotifierProvider<TaskSettingsNotifier, TaskSettings>(
  TaskSettingsNotifier.new,
  name: 'taskSettings',
);

class TaskSettingsNotifier extends Notifier<TaskSettings> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  TaskSettings build() {
    final prefs = ref.watch(preferencesProvider);
    return TaskSettings(
      budget: prefs.getInt(TaskKeys.budget) ?? defaultTaskBudget,
      usedToday: PrefsTaskBudget(prefs).usedOn(DateTime.now()),
    );
  }

  Future<void> setBudget(int budget) async {
    if (!taskBudgets.contains(budget)) throw ArgumentError('$budget 不是可选的上限');
    await _prefs.setInt(TaskKeys.budget, budget);
    state = TaskSettings(budget: budget, usedToday: state.usedToday);
  }
}

/// 每日额度记在设置里：前台后台读同一份。日子变了从零算。
class PrefsTaskBudget implements TaskBudget {
  PrefsTaskBudget(this._prefs);

  final SharedPreferencesWithCache _prefs;

  int usedOn(DateTime now) {
    final saved = _prefs.getString(TaskKeys.used);
    if (saved == null) return 0;
    final [day, count] = saved.split(' ');
    return day == ymd(now) ? int.parse(count) : 0;
  }

  @override
  Future<bool> available(DateTime now) async => usedOn(now) < (_prefs.getInt(TaskKeys.budget) ?? defaultTaskBudget);

  @override
  Future<void> spend(DateTime now) => _prefs.setString(TaskKeys.used, '${ymd(now)} ${usedOn(now) + 1}');

  @override
  Future<bool> noticed(DateTime now) async => _prefs.getString(TaskKeys.budgetNoticed) == ymd(now);

  @override
  Future<void> markNoticed(DateTime now) => _prefs.setString(TaskKeys.budgetNoticed, ymd(now));
}

/// 自动任务的通知编号：2000000 起，与提醒的各段（到 900000 为止）分开。同一个任务的
/// 新通知盖掉旧的。
int taskNoticeId(String taskId) => 2000000 + (int.parse(taskId) ~/ 1000) % 1000000;

/// 自动任务的通知：各任务那一个（200 万段）与相对课表的各次（300 万段）。
bool isTaskNoticeId(int id) => id >= 2000000 && id < TaskRunner.classNoticeBase + TaskRunner.classNoticeRange;

/// 自动任务对外的几个口子：发通知、看排着的通知、撤通知、到点叫醒。前台后台各给各的。
class TaskOutlet {
  const TaskOutlet({
    required this.notify,
    required this.pendingNotices,
    required this.cancelNotice,
    required this.wakeAt,
  });

  final Future<void> Function(TaskNotice notice) notify;
  final Future<List<int>> Function() pendingNotices;
  final Future<void> Function(int id) cancelNotice;
  final Future<void> Function(DateTime at) wakeAt;
}

/// 跑一遍全部任务。[container] 是前台或后台的容器。
Future<void> runTasks(ProviderContainer container, {required TaskOutlet outlet, required L10n l10n}) async {
  await TaskRunner(await _env(container, outlet, l10n)).runAll();
  container.invalidate(tasksProvider);
}

/// 课表更新了：相对课表的任务按新课表重排。
/// 有新事件了：等这几类事件的任务各跑一次（见 [TaskRunner.runEvents]）。
Future<void> runEventTasks(ProviderContainer container, Set<String> kinds,
    {required TaskOutlet outlet, required L10n l10n}) async {
  await TaskRunner(await _env(container, outlet, l10n)).runEvents(kinds);
  container.invalidate(tasksProvider);
}

Future<void> planClassTasks(ProviderContainer container, {required TaskOutlet outlet, required L10n l10n}) async {
  await TaskRunner(await _env(container, outlet, l10n)).planClasses();
  container.invalidate(tasksProvider);
}

/// 通知设置变了：已排给系统的任务通知按现在的设置重排。
Future<void> planTaskNotices(ProviderContainer container, {required TaskOutlet outlet, required L10n l10n}) async {
  await TaskRunner(await _env(container, outlet, l10n)).planNotices();
  container.invalidate(tasksProvider);
}

Future<TaskEnv> _env(ProviderContainer container, TaskOutlet outlet, L10n l10n) async {
  final prefs = container.read(preferencesProvider);
  final clock = container.read(assistantClockProvider);
  return TaskEnv(
    store: container.read(taskStoreProvider),
    runAgent: (task, block) => _runAgent(container, task, block, l10n),
    notify: outlet.notify,
    budget: PrefsTaskBudget(prefs),
    now: clock,
    l10n: l10n,
    classEnd: (at) => _classEnd(container, at),
    // 与提醒共用一个开关，存在提醒的设置里。
    quietInClass: () => container.read(reminderSchedulerProvider).settings.quietInClass,
    classes: () => _classes(container),
    pendingNotices: outlet.pendingNotices,
    cancelNotice: outlet.cancelNotice,
    wakeAt: outlet.wakeAt,
    events: appEventLog,
  );
}

/// 缓存的日程里的课（与上课提醒同一份：已换上调课、补上门户日程漏的课），班级名换成
/// 课程名。日程还没取到为空：不为这个去取数，取到时观察者会叫 [planClassTasks]。
Future<List<ClassSession>?> _classes(ProviderContainer c) async {
  final outlook = c.read(scheduleOutlookProvider).value;
  if (outlook == null) return null;
  final courses = await c.read(scheduleCoursesProvider.future);
  return [
    for (final day in outlook.days)
      for (final e in day.events)
        if (e.categoryId == scheduleClassCategory && !e.allDay)
          ClassSession(from: e.from, to: e.to, course: courses[e.title]?.course ?? e.title),
  ];
}

/// 这一刻在上课的话，那节课几点下课（与提醒同一条规则，见 [classEndAt]）。课表取缓存
/// （不为这个去取数）；取不到就当不在上课。
Future<DateTime?> _classEnd(ProviderContainer c, DateTime at) async {
  final outlook = c.read(scheduleOutlookProvider).value;
  return outlook == null ? null : classEndAt(classSpans(outlook.days), at);
}

/// 任务对话用的系统提示与工具：后台与前台一字不差，同一段对话的前缀缓存才命中。不带
/// 记忆（任务对话不读写「关于你」），多两个只在任务对话里的工具（task_note、task_done）。
///
/// 后台进程还没有全 App 的内核，两边都只装 App 自带的这两个。
({ChatMessage system, List<AgentTool> tools, List<AgentTool> deferred}) taskPrompt(SiteDirectory directory) {
  final kernel = Kernel();
  unawaited(kernel.install(CommonToolsPlugin()));
  unawaited(kernel.install(ConversationToolsPlugin.task()));
  final input = ToolsInput(directory);
  return (
    system: ChatMessage.system(systemPrompt(memory: false)),
    tools: kernel.get(agentTools, input),
    deferred: kernel.get(agentDeferredTools, input),
  );
}

/// 任务对话的授权关：核对记录由任务的原话、用户在任务对话里说的话、最近办成的几步重建
/// （见 [taskCheckRecord]）；办成一步立刻记进任务记录。
Authorizer taskAuthorizer({
  required AgentTask task,
  required List<TaskLogEntry> log,
  required LlmConfig llm,
  required CheckModel Function(LlmConfig) checkModel,
  required AuthStore store,
  required AuthLog authLog,
  required TaskStore tasks,
  required DateTime Function() now,
}) => Authorizer(
  store: store,
  checker: IntentChecker(
    connect: (model) =>
        checkModel(model == null ? llm : LlmConfig(baseUrl: llm.baseUrl, apiKey: llm.apiKey, model: model)),
    defaultModel: () => llm.model.trim(),
    record: taskCheckRecord(task, log),
  ),
  now: now,
  log: authLog,
  onExecuted: (intent) => unawaited(tasks.append(task.id, TaskDoneEntry(now(), intent))),
);

/// 后台唤醒一次：在任务自己的对话里发 [block]，后台 Remi 照原话查、判断、办理。消息
/// 随定随记进任务记录；办成的一步由授权关立刻记下（见 [taskAuthorizer]）。
Future<TaskRunResult> _runAgent(ProviderContainer c, AgentTask task, String block, L10n l10n) async {
  final settings = await c.read(assistantConfigProvider.future);
  final llm = settings.llm;
  if (!llm.complete) throw StateError('助手的模型服务没有设置完整');
  final store = c.read(taskStoreProvider);
  final clock = c.read(assistantClockProvider);
  final now = clock();
  final log = await store.log(task.id);
  final model = c.read(chatModelFactoryProvider)(llm);
  final directory = await c.read(siteDirectoryProvider.future);
  final (:system, :tools, :deferred) = taskPrompt(directory);
  var history = taskHistory(log);
  // 用户在任务对话里没回答 Remi 的提问就走了：那次调用在这里收尾，否则带着调用、没有
  // 结果的回复后面接不了这一条。
  final last = history.lastOrNull;
  final closing = [
    if (last != null && last.role == ChatRole.assistant)
      for (final call in last.toolCalls)
        ChatMessage.tool(callId: call.id, content: encodeToolResult({'answer': null, 'note': '用户没有回答，这次是后台唤醒。'})),
  ];
  final message = ChatMessage.user(block);
  int estimate() => estimateHistory(
    history: history,
    next: [message],
    measured: null,
    system: system,
    tools: [for (final t in tools) t.spec],
    withReasoning: llm.echoesReasoning,
  );
  final never = Completer<void>().future;
  history = [...history, ...closing];
  // 收尾的几条与这一条随第一批定下来的消息一起记：在那之前出错，记录就停在上次的回复
  // 上，不会留下一条没有回复的用户消息，与下次的那条相连（DeepSeek 的推理模型对此报
  // 400）。压缩了的，收尾的那几条已在压缩后的历史里。
  var unsaved = <ChatMessage>[...closing, message];
  final window = presetWindow(llm.model) ?? defaultContextWindow;
  if (overBudget(estimate(), window)) {
    if (await const Compaction().run(
          model,
          system: system,
          tools: [for (final t in tools) t.spec],
          history: history,
          cancelled: never,
          window: window,
          force: false,
          pending: false,
          withReasoning: llm.echoesReasoning,
          next: [message],
        )
        case final shorter?) {
      history = shorter;
      unsaved = [message];
      await store.append(task.id, TaskCompactedEntry(now, shorter));
    }
  }
  final authorizer = taskAuthorizer(
    task: task,
    log: log,
    llm: llm,
    checkModel: c.read(checkModelFactoryProvider),
    store: c.read(authStoreProvider),
    authLog: c.read(authLogProvider),
    tasks: store,
    now: clock,
  );
  final images = c.read(imageInputStoreProvider).support(llm);
  // 任务自己的 /work：后台每一遍与任务对话共用，这一遍跑完就关。
  final workspace = ChatWorkspace(shell: loadShell, workDir: store.workDir(task.id), apps: UserApps.sourceMounts);
  final box = ToolBox(
    tools,
    deferred: deferred,
    apps: miniAppSource(() => c.read(capabilityRegistryProvider)),
    authorizer: authorizer,
    codeRuntime: loadCodeRuntime,
    context: ToolContext(
      data: c.read(assistantDataProvider)(l10n.campusMain),
      refs: RefTable(),
      now: now,
      tasks: store,
      auth: authorizer.store,
      history: c.read(hallHistoryProvider),
      said: [for (final w in task.instruction) w.text],
      words: task.instruction,
      taskId: task.id,
      images: images,
      places: c.read(placeSourceProvider),
      amapClient: c.read(amapClientFactoryProvider),
      workspace: workspace,
    ),
  );

  final text = StringBuffer();
  final steps = <({String text, String? denied})>[];
  final calls = <String, (ToolCall, StepTopic)>{};
  final cards = <(AssistantCard, String)>[];
  // 后台这一遍只有一问：不主动压缩，超长被拒时由循环压。
  try {
    await for (final event in AgentSession().run(
      model: model,
      system: system,
      tools: box,
      history: [...history, message],
      cancelled: never,
      images: images,
    )) {
      switch (event) {
        case AgentText(text: final piece):
          text.write(piece);
        case StepStarted(:final call, :final topic):
          // 先说了话再调工具：那段是开场白，不算写给用户的话。
          text.clear();
          calls[call.id] = (call, topic);
        case StepFinished(:final callId, :final run):
          // 登录态没了：后台这一遍到此为止，交给调用方提示重新登录（见 [TaskRunner.run]），
          // 不让 Remi 把「请重新登录」写成这次的结论。
          if (run.error case final SessionExpired expired) throw expired;
          final (call, topic) = calls[callId]!;
          steps.add((text: stepDone(l10n, topic), denied: run.auth == null ? null : authNote(l10n, run.auth!)));
          for (final card in run.output?.cards ?? const <AssistantCard>[]) {
            // 同一张申请表填了几次：只留最后那张。
            if (card case HallFillCard(:final filling)) {
              cards.removeWhere((c) => c.$1 is HallFillCard && (c.$1 as HallFillCard).filling == filling);
            }
            cards.add((card, call.name));
          }
        case AgentCommitted(:final messages):
          await store.append(task.id, TaskMessagesEntry(clock(), [...unsaved, ...messages]));
          unsaved = const [];
        case AgentCompacted(history: final shorter):
          // 压缩后的历史已经含这一条。
          await store.append(task.id, TaskCompactedEntry(clock(), shorter));
          unsaved = const [];
        case AgentAsked(:final callId, :final question):
          // 后台没人回答：这次调用当场收尾，问题写给用户，用户在任务对话里回答。
          await store.append(
            task.id,
            TaskMessagesEntry(clock(), [
              ChatMessage.tool(
                callId: callId,
                content: encodeToolResult({'answer': null, 'note': '后台运行，用户不在。这个问题已作为这次的话通知用户，等用户在任务对话里回答。'}),
              ),
            ]),
          );
          text
            ..clear()
            ..write(question);
        case AgentReasoning() || AgentThoughtEnded() || AgentRoundSkipped() || AgentRetrying() || AgentFinished():
          break;
      }
    }
  } finally {
    workspace.dispose();
  }
  final records = [for (final (card, tool) in cards) ?recordOf(card, tool: tool)];
  return TaskRunResult(
    // 后台的回答作为通知发出：建议那一行（界面上的按钮）去掉。
    text: stripCites(splitSuggestions(text.toString()).text).trim(),
    steps: steps,
    cards: records,
    acted: records.where((r) => r is BookedRecord || r is DoneRecord).length,
  );
}
