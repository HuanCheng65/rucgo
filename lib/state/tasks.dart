/// 自动任务：存哪、设置（每日后台模型调用上限）、怎么跑。「上课期间不通知」与任务通知的
/// 开关在提醒的设置里（设置 › 通知）。
///
/// 到点了由 `state/due.dart` 统一叫起，这里是它的一个来源（[lookTasks]），前台后台一样。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/model_usage.dart';
import '../events/event_log.dart';
import '../agent/agent_loop.dart';
import '../agent/authorization.dart';
import '../agent/campus/directory.dart';
import '../agent/chat.dart';
import '../agent/agent_line.dart';
import '../agent/agents.dart';
import '../agent/citations.dart';
import '../agent/intent_check.dart';
import '../agent/llm_client.dart';
import '../agent/long_answer.dart';
import '../agent/long_work.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_brief.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tasks/task_result.dart';
import '../agent/tasks/task_runner.dart';
import '../agent/tasks/task_store.dart';
import '../agent/tasks/task_wakes.dart';
import '../agent/code_mode.dart' show loadCodeRuntime;
import '../agent/views.dart' show ViewItem;
import '../agent/workspace.dart';
import '../miniapp/user_apps.dart';
import '../agent/prompt.dart' show serviceContext;
import '../agent/tool.dart';
import '../agent/tools/tasks.dart' show taskDoneName, taskNextName, taskUpdateName;
import '../agent/tools/todo.dart' show WorkStep, WorkSteps, todoName;
import '../plugins/agent_services.dart';
import '../plugins/kernel.dart' show Plugin;
import '../agent/tools/ask_user.dart' show AskUserTool;
import '../agent/tools/format.dart';
import '../mail/mail_account.dart' show MailAccount;
import '../mail/mail_desk.dart' show MailDesk;
import '../l10n/l10n.dart';
import '../net/http_client.dart' show SessionExpired;
import '../reminders/reminder_plan.dart' show classEndAt, classSpans, scheduleClassCategory;
// 过程行每一步的字与助手主对话同一处取（后台记下的过程与前台一样）。
import '../ui/assistant/step_lines.dart';
import 'agent_thread.dart';
import 'agents.dart';
import 'assistant.dart';
import 'chat_log.dart';
import 'chat_log_writer.dart';
import 'authorization.dart' show authLogProvider, authStoreProvider;
import 'hall_history.dart';
import 'mcp.dart' show mcpHubProvider, mcpServersProvider, taskServices;
import 'mail.dart' show mailAccountsProvider, mailDeskProvider;
import 'capabilities.dart' show capabilityRegistryProvider, miniAppSource;
import 'places.dart';
import 'dependencies.dart';
import 'due.dart';
import 'portal.dart';
import 'plugged.dart';
import 'plugins.dart' show pluginKernelProvider, warmHooks;

/// 存在设置里的几项。
abstract final class TaskKeys {
  static const budget = 'tasks.budget';

  /// 今天用了几次：存成「2026-12-02 3」。
  static const used = 'tasks.used';

  /// 哪一天通知过额度用完：存成「2026-12-02」。
  static const budgetNoticed = 'tasks.budgetNoticed';

  /// 有「完成」以前办完的那些处理过了，见 [_settleOld]。
  static const settled = 'tasks.settled';

  static const all = {budget, used, budgetNoticed, settled};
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

/// 有任务建了、改了、删了。
class TaskChanges extends ChangeNotifier {
  void ping() => notifyListeners();
}

final taskChangesProvider = Provider<TaskChanges>((ref) => TaskChanges(), name: 'taskChanges');

/// 任务 [id] 现在怎么样了。已经删除的为空。
final taskBriefProvider = FutureProvider.autoDispose.family<TaskBrief?, String>((ref, id) async {
  final running = ref.watch(runningTasksProvider);
  _follow(ref, () => running.busy(id));
  final task = await ref.watch(taskStoreProvider).get(id);
  return task == null ? null : _brief(ref.container, task);
}, name: 'taskBrief');

/// 全部任务，最近动过的在前。以前的版本里删除的不列。
final taskListProvider = FutureProvider.autoDispose<List<TaskBrief>>((ref) async {
  final running = ref.watch(runningTasksProvider);
  _follow(ref, () => {...running.busyIds}.join(' '));
  final store = ref.watch(taskStoreProvider);
  await _settleOld(store, ref.read(preferencesProvider), ref.read(assistantClockProvider)());
  final briefs = [
    for (final task in await store.all())
      if (task.state != TaskState.cancelled || task.cancelledAt != null) await _brief(ref.container, task),
  ];
  return briefs..sort((a, b) => b.at.compareTo(a.at));
}, name: 'taskList');

/// 等用户处理的有几件。
final tasksToDoProvider = Provider.autoDispose<int>(
  (ref) => ref.watch(taskListProvider).value?.where((b) => b.group == TaskGroup.todo).length ?? 0,
  name: 'tasksToDo',
);

/// 任务改过、[busy] 变了时重新读。
void _follow(Ref ref, Object Function() busy) {
  final running = ref.read(runningTasksProvider);
  final changes = ref.watch(taskChangesProvider);
  final before = busy();
  void changed() => ref.invalidateSelf();
  void ran() => busy() == before ? null : ref.invalidateSelf();
  changes.addListener(changed);
  running.addListener(ran);
  ref.onDispose(() {
    changes.removeListener(changed);
    running.removeListener(ran);
  });
}

Future<TaskBrief> _brief(ProviderContainer c, AgentTask task) async => TaskBrief.read(
  c.read(taskStoreProvider),
  task,
  busy: c.read(runningTasksProvider).busy(task.id),
  sessions: task.active && task.wakes.any((w) => w is ClassWake) ? await _classes(c) : null,
);

/// 有「完成」以前办完的那些，用户早就看过了：头一次列出时都算已完成，不堆在「待处理」里。
Future<void> _settleOld(TaskStore store, SharedPreferencesWithCache prefs, DateTime now) async {
  if (prefs.getBool(TaskKeys.settled) ?? false) return;
  await prefs.setBool(TaskKeys.settled, true);
  for (final task in await store.all()) {
    if (task.active || task.state == TaskState.invalid) continue;
    final tail = await store.tail(task.id, (e) => e is TaskRunEntry && !nothingNew(e));
    if (tail.every((e) => e is! TaskReviewedEntry)) await store.append(task.id, TaskReviewedEntry(now));
  }
}

/// 别处改过任务：列表和任务页重新读。
void _reread(ProviderContainer c) => c
  ..invalidate(taskListProvider)
  ..invalidate(taskBriefProvider);

/// 用户取消了以后的办理，结果和对话都留着。
Future<void> cancelTask(WidgetRef ref, String id) async {
  final store = ref.read(taskStoreProvider);
  final task = await store.get(id);
  if (task == null || !task.active) return;
  await store.put(task.cancel(ref.read(assistantClockProvider)()));
  _refreshTask(ref, id);
  ref.read(assistantChatProvider.notifier).note('用户在任务页取消了任务「${task.name}」，以后不再办理。');
}

void _refreshTask(WidgetRef ref, String id) => ref
  ..invalidate(taskBriefProvider(id))
  ..invalidate(taskListProvider);

/// 每日后台模型调用上限与今天用掉的。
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

/// 自动任务对外的几个口子：发通知、看排着的通知、撤通知。
class TaskOutlet {
  const TaskOutlet({
    required this.notify,
    required this.pendingNotices,
    required this.cancelNotice,
  });

  final Future<void> Function(TaskNotice notice) notify;
  final Future<List<int>> Function() pendingNotices;
  final Future<void> Function(int id) cancelNotice;
}

/// 自动任务里到点了的，与以后的各次。[container] 是前台或后台的容器。
Future<DueLook> lookTasks(ProviderContainer container, {required TaskOutlet outlet, required L10n l10n}) async {
  final runner = TaskRunner(await _env(container, outlet, l10n));
  final (:due, :later) = await runner.look();
  Future<void> then(Future<void> Function() job) async {
    try {
      await job();
    } finally {
      _reread(container);
    }
  }

  return (
    due: [
      for (final d in due)
        DueWork(
          key: d.task.id,
          name: d.task.name,
          due: d.at,
          exact: d.task.exact,
          run: () => then(() => runner.execute(d)),
          giveUp: (error) => then(() => runner.giveUp(d, error, tries: dueTries)),
        ),
    ],
    later: [for (final d in later) (at: d.at, exact: d.task.exact, key: d.task.id, name: d.task.name)],
  );
}

/// 课表更新了：只提醒的、相对课表的任务按新课表重排。
Future<void> planClassTasks(ProviderContainer container, {required TaskOutlet outlet, required L10n l10n}) async {
  await TaskRunner(await _env(container, outlet, l10n)).planClasses();
  _reread(container);
}

/// 通知设置变了：已排给系统的任务通知按现在的设置重排。
Future<void> planTaskNotices(ProviderContainer container, {required TaskOutlet outlet, required L10n l10n}) async {
  await TaskRunner(await _env(container, outlet, l10n)).planNotices();
  _reread(container);
}

/// 上级给任务 [id] 发了一条消息，见 [TaskRunner.tell]。
Future<void> tellTask(
  ProviderContainer container,
  String id,
  AgentMessage message, {
  PressedStep? pressed,
  void Function()? onSeen,
  required TaskOutlet outlet,
  required L10n l10n,
}) async {
  final running = container.read(runningTasksProvider)._begin(id);
  try {
    await TaskRunner(await _env(container, outlet, l10n, onSeen: onSeen)).tell(id, message, pressed: pressed);
  } finally {
    running._over(id);
  }
  _reread(container);
}

/// 自动任务与单独办一件事的 Agent 在 [agentTypes] 里的编号。
const taskKind = 'task';
const generalKind = 'general';

/// 办这个任务的是哪一种 Agent。两种办法一样，差别只在谁起的头。
String agentTypeOf(AgentTask task) => task.spawned ? generalKind : taskKind;

/// 正在后台办的一件：办到哪一步，用户又说了什么。
class RunningTask extends ChangeNotifier {
  RunningTask(this.task, this.line, {AgentMessage? message})
      : woken = message == null,
        words = [?message?.words],
        files = [...?message?.files];

  final AgentTask task;
  final AgentLine line;

  /// 到了时间、有了新记录自己醒来的，没有人说话。
  final bool woken;

  /// 从什么时候开始办的；还没开始为空。
  DateTime? get since => _since;
  DateTime? _since;

  /// 引起这一次的、途中又说的用户原话，与随它们来的文件。
  final List<UserWords> words;
  final List<String> files;

  /// 接着上次停下的办，上次没做完的清单；没有为空。
  List<WorkStep> unfinished = const [];

  /// 这一次的过程与正在写的回答；还没开始为空。
  ReplyTurn? get reply => _reply;
  ReplyTurn? _reply;

  /// 这一次交出去的、改过的结果，按路径：正改到哪了。
  Map<String, String> get results => _results;
  Map<String, String> _results = const {};

  final _stopping = Completer<void>();

  /// 用户叫停：正在做的那一步做完就停下，结果不再告诉主对话。
  void stop() {
    if (!_stopping.isCompleted) _stopping.complete();
  }

  static const _textInterval = Duration(milliseconds: 32);
  Timer? _due;

  /// 回答的字来得密，隔一会儿才报一次。
  void _show(ReplyTurn Function() reply, {required bool soon}) {
    if (soon) {
      _due?.cancel();
      _due = null;
      _reply = reply();
      notifyListeners();
    } else {
      _due ??= Timer(_textInterval, () => _show(reply, soon: true));
    }
  }

  void _heard(AgentMessage message) {
    if (message.words case final said?) words.add(said);
    files.addAll(message.files);
    notifyListeners();
  }

  @override
  void dispose() {
    _due?.cancel();
    super.dispose();
  }
}

/// 正在后台办的几件，按任务编号。办起来、停下时通知。
class RunningTasks extends ChangeNotifier {
  final _all = <String, RunningTask>{};

  Iterable<RunningTask> get all => _all.values;
  RunningTask? find(String id) => _all[id];

  /// 停下了、还没记完的，与记完的是怎么结束的。
  final _settling = <String>{};
  final _ends = <String, TaskRunEnd>{};

  /// 正在办，或刚停下、还没记完。
  bool busy(String id) => _all.containsKey(id) || _settling.contains(id);

  Iterable<String> get busyIds => [..._all.keys, ..._settling];

  /// 这次打开 App 以后办完过的，最后那次怎么结束的。
  TaskRunEnd? ended(String id) => _ends[id];

  /// 主对话叫它办的，从收到那条消息到结果告诉了用户为止，各有几条。
  final _handling = <String, int>{};

  Iterable<String> get handling => _handling.keys;

  RunningTasks _begin(String id) {
    _handling.update(id, (n) => n + 1, ifAbsent: () => 1);
    notifyListeners();
    return this;
  }

  void _over(String id) {
    final left = _handling[id]! - 1;
    left == 0 ? _handling.remove(id) : _handling[id] = left;
    notifyListeners();
  }

  /// 停下来，等这一次记完。没在办的立即返回。
  Future<void> halt(String id) async {
    while (busy(id)) {
      final changed = Completer<void>();
      void done() => changed.isCompleted ? null : changed.complete();
      addListener(done);
      _all[id]?.stop();
      await changed.future;
      removeListener(done);
    }
  }

  void _settled(String id, TaskRunEnd end) {
    _settling.remove(id);
    _ends[id] = end;
    notifyListeners();
  }

  void _add(RunningTask running) {
    _all[running.task.id] = running;
    notifyListeners();
  }

  void _remove(RunningTask running, {required bool settling}) {
    final id = running.task.id;
    if (identical(_all[id], running)) _all.remove(id);
    if (settling) _settling.add(id);
    notifyListeners();
    running.dispose();
  }
}

/// 停下到了时间正在办的。
void stopTasks(ProviderContainer c) {
  for (final running in [...c.read(runningTasksProvider).all]) {
    if (running.woken || !running.task.spawned) running.stop();
  }
}

final runningTasksProvider = Provider<RunningTasks>((ref) => RunningTasks(), name: 'runningTasks');

/// 任务 [id] 的结果各版，见 [taskResults]。办起来、办完、撤销以后重新读。
final taskResultsProvider = FutureProvider.autoDispose.family<TaskResults, String>((ref, id) async {
  final all = ref.watch(runningTasksProvider);
  final busy = all.busy(id);
  void changed() => all.busy(id) == busy ? null : ref.invalidateSelf();
  all.addListener(changed);
  ref.onDispose(() => all.removeListener(changed));
  return taskResults(await ref.watch(taskStoreProvider).log(id));
}, name: 'taskResults');

/// 撤销结果的最后一次修改。正在办的不能撤。
Future<void> undoTaskResult(WidgetRef ref, String id) async {
  if (ref.read(runningTasksProvider).busy(id)) return;
  await ref.read(taskStoreProvider).append(id, TaskResultUndoneEntry(ref.read(assistantClockProvider)()));
  ref.invalidate(taskResultsProvider(id));
}

/// 开始办以前，工作区里的结果照记录 [log] 写回去：用户撤销过的、直接发出来没有存成文件的。返回每一份现在的样子。
Future<Map<String, TaskResult>> restoreResults(List<TaskLogEntry> log, ChatWorkspace workspace) async {
  final docs = {for (final d in taskResults(log).docs) d.path: d};
  final undone = log.lastIndexWhere((e) => e is TaskResultUndoneEntry) > log.lastIndexWhere((e) => e is TaskMessagesEntry);
  for (final d in docs.values) {
    if (undone || workspace.fileAt(d.path) == null) await workspace.putText(d.path, d.text);
  }
  return docs;
}

/// 改过的全文记进任务记录。[found] 是这一次查到的，标注的来源从里面找。
Future<void> keepResults(
  TaskStore store,
  String task,
  Map<String, TaskResult> before,
  Map<String, String> changed, {
  required DateTime at,
  required Map<String, ViewItem> found,
}) async {
  for (final MapEntry(key: path, value: text) in changed.entries) {
    final items = {...?before[path]?.sources, ...found};
    await store.append(task, TaskResultEntry(at, path: path, text: text, sources: citedItems(text, items)));
  }
}

/// 与 [before] 相比改过的结果，按路径；[handed] 是新交出去的。
Future<Map<String, String>> changedResults(ChatWorkspace workspace, Map<String, TaskResult> before, [Set<String> handed = const {}]) async => {
  for (final path in {...before.keys, ...handed})
    if (await workspace.readText(path) case final text? when text.trim().isNotEmpty && text != before[path]?.text) path: text,
};

/// 用户看过、满意了。
Future<void> reviewTask(WidgetRef ref, String id) async {
  await ref.read(taskStoreProvider).append(id, TaskReviewedEntry(ref.read(assistantClockProvider)()));
  ref.invalidate(taskResultsProvider(id));
  _refreshTask(ref, id);
}

/// 办 [task] 的那个 Agent，还没有时启动一个。
Future<AgentRecord> agentFor(Agents agents, AgentTask task) async => switch (await agents.latest(agentTypeOf(task), task.id)) {
      final agent? when agent.reports => agent,
      _ => await agents.start(AgentRequest(type: agentTypeOf(task), name: task.name, subject: task.id, words: task.instruction)),
    };

Future<AgentRecord?> _agentOf(ProviderContainer c, AgentTask task) =>
    c.read(agentsProvider).latest(agentTypeOf(task), task.id);

/// 结果发给上级。主对话里说的是哪一次，编号由任务与那一刻定。
Future<MessageReceipt?> _report(ProviderContainer c, AgentTask task, TaskRunEntry entry, ChildOutcome outcome, {String? result}) => _toParent(
  c,
  task,
  outcome,
  entry.text.isEmpty ? entry.headline : entry.text,
  key: '${task.id}@${entry.at.toIso8601String()}',
  run: entry.at,
  options: entry.options,
  files: entry.files,
  report: result == null ? '' : resultReport(result, name: task.name),
);

/// 途中发来的一条：上级告诉用户的，也发通知。
Future<void> _update(ProviderContainer c, TaskOutlet outlet, AgentTask task, ToldMessage message, {required String key, required bool waited}) async {
  final text = message.text;
  final heard = await _toParent(c, task, ChildOutcome.update, text, key: key, files: [for (final f in message.files) if (!isReadable(f)) f]);
  if (heard != null && heard.said == null) return;
  await outlet.notify(TaskNotice(task: task, title: task.name, body: heard?.said ?? briefOf(text), inChat: heard != null, waited: waited));
}

Future<MessageReceipt?> _toParent(
  ProviderContainer c,
  AgentTask task,
  ChildOutcome outcome,
  String text, {
  required String key,
  DateTime? run,
  List<String> options = const [],
  List<String> files = const [],
  String report = '',
}) async {
  try {
    final agent = await _agentOf(c, task);
    if (agent == null || !agent.reports) return null;
    return await c.read(agentsProvider).send(
      AgentMessage(
        from: agent.id,
        to: agent.parent,
        at: c.read(assistantClockProvider)(),
        text: text,
        key: key,
        part: ChildPart(kind: agent.type, id: task.id, name: task.name, outcome: outcome, agent: agent.id, run: run, files: files, report: report),
        options: options,
      ),
    );
  } on Object catch (error, stack) {
    // 上级没收成不能挡住通知。
    Zone.current.handleUncaughtError(error, stack);
    return null;
  }
}

/// [onSeen] 在主对话发来的那条写进任务记录以后调。
Future<TaskEnv> _env(ProviderContainer container, TaskOutlet outlet, L10n l10n, {void Function()? onSeen}) async {
  final prefs = container.read(preferencesProvider);
  final clock = container.read(assistantClockProvider);
  final telling = <Future<void>>[];
  return TaskEnv(
    store: container.read(taskStoreProvider),
    runAgent: (task, block) => _runAgent(container, outlet, telling, task, block, l10n),
    tellAgent: (task, block, message, pressed) =>
        _runAgent(container, outlet, telling, task, block, l10n, message: message, pressed: pressed, onSeen: onSeen),
    // 一直是同一个 Agent，主对话记得的编号才一直能用。以前没有上级的重新启动一个，现在也许有了。
    start: (task) => agentFor(container.read(agentsProvider), task),
    agentOf: (task) => _agentOf(container, task),
    telling: telling,
    onSettled: container.read(runningTasksProvider)._settled,
    busy: container.read(runningTasksProvider).busy,
    report: (task, entry, outcome, {result}) => _report(container, task, entry, outcome, result: result),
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
    events: appEventLog,
  );
}

/// 缓存的日程里的课（与上课提醒同一份：已换上调课、补上门户日程漏的课），班级名换成
/// 课程名。日程还没取到为空：不为这个去取数，取到时观察者会叫 [planClassTasks]。
Future<List<ClassSession>?> _classes(ProviderContainer c) async {
  final outlook = c.read(scheduleOutlookProvider).value;
  if (outlook == null) return null;
  final courses = await c.readSettled(scheduleCoursesProvider.future);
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

/// 任务对话另外要装什么：由办它的 Agent 有没有上级定。前台后台一样，前缀缓存才接得上；
/// [line] 与接着办的 [history] 只有后台正在办的那份有。
({String profile, List<Plugin> plugins}) taskConversation(AgentRecord? agent, {AgentLine? line, List<ChatMessage> history = const []}) => (
  profile: ProfilesPlugin.task,
  // 先装的后改提示，它的那段才排在前面。
  plugins: [
    if (agent?.reports ?? false) ...[
      AgentReportsPlugin(line, keeps: true),
      TaskWakesPlugin(reports: true),
      LongWorkPlugin.of(history),
    ] else
      TaskWakesPlugin(reports: false),
  ],
);

/// 任务对话的系统提示与工具（[sessionPrompt]）按这份输入组：后台与前台一字不差，同一段对话的前缀
/// 缓存才命中。所以只带两边都一样的，服务页的功能不写。
PromptInput taskPromptInput(SiteDirectory directory, DateTime now, {bool mail = false}) =>
    PromptInput(directory: directory, now: now, mail: mail);

/// Remi 能读的邮箱：用户接了、允许 Remi 读的才有。
Future<MailDesk?> remiMail({
  required Future<List<MailAccount>> Function() accounts,
  required MailDesk Function() desk,
}) async {
  try {
    return (await accounts()).any((a) => a.remi) ? desk() : null;
  } on Object {
    return null;
  }
}

/// 任务对话的授权关：核对记录由任务的原话、用户在任务对话里说的话、最近办成的几步重建
/// （见 [taskCheckRecord]）；办成一步立刻记进任务记录。
AuthSession taskAuthSession({
  required AgentTask task,
  required List<TaskLogEntry> log,
  required LlmConfig llm,
  required CheckModel Function(LlmConfig) checkModel,
  required AuthStore store,
  required AuthLog authLog,
  required TaskStore tasks,
  required DateTime Function() now,
}) => AuthSession(
  store: store,
  connect: (model) =>
      checkModel(model == null ? llm : llm.withModel(model)),
  defaultModel: () => llm.model.trim(),
  record: taskCheckRecord(task, log),
  now: now,
  log: authLog,
  onExecuted: (intent) => unawaited(tasks.append(task.id, TaskDoneEntry(now(), intent))),
);

/// 后台唤醒一次：在任务自己的对话里发 [block]，后台 Remi 照原话查、判断、办理。消息
/// 随定随记进任务记录；办成的一步由授权关立刻记下（见 [taskAuthSession]）。
///
/// [message] 是引起这一次的主对话的消息（到点自己醒的为空），[pressed] 是待确认卡片上按下的那一步。
///
/// 办的时候登记在 [runningTasksProvider]：主对话又发来的，下一步就看到。
Future<TaskRunResult> _runAgent(
  ProviderContainer c,
  TaskOutlet outlet,
  List<Future<void>> telling,
  AgentTask task,
  String block,
  L10n l10n, {
  AgentMessage? message,
  PressedStep? pressed,
  void Function()? onSeen,
}) async {
  final all = c.read(runningTasksProvider);
  final since = c.read(assistantClockProvider)();
  final waited = message != null;
  final line = AgentLine(
    since: since,
    bookkeeping: const {taskNextName, taskUpdateName, taskDoneName, todoName},
    onUpdate: (message, nth) => telling.add(
      _update(
        c,
        outlet,
        task,
        message,
        key: '${task.id}@${since.toIso8601String()}#$nth',
        waited: waited,
      )..ignore(),
    ),
  );
  final running = RunningTask(task, line, message: message);
  all._add(running);
  var ok = false;
  try {
    final result = await _run(c, running, block, l10n, message: message, pressed: pressed, onSeen: onSeen);
    ok = true;
    return result;
  } finally {
    all._remove(running, settling: waited);
    line.close(ok: ok);
  }
}

Future<TaskRunResult> _run(
  ProviderContainer c,
  RunningTask running,
  String block,
  L10n l10n, {
  AgentMessage? message,
  PressedStep? pressed,
  void Function()? onSeen,
}) async {
  final RunningTask(:task, :line) = running;
  final settings = await c.read(assistantConfigProvider.future);
  final llm = settings.llm.forUse(ModelUseKind.task, task.id);
  if (!llm.complete) throw StateError('助手的模型服务没有设置完整');
  final store = c.read(taskStoreProvider);
  final clock = c.read(assistantClockProvider);
  final now = running._since = clock();
  final log = await store.log(task.id);
  final agent = await _agentOf(c, task);
  final linked = agent?.reports ?? false;
  final said = message?.words;
  final directory = await c.read(siteDirectoryProvider.future);
  // 写完一批再往下走：写不进去，这一遍就算失败。
  final writes = <Future<void>>[];
  Future<void> written() async {
    final batch = [...writes];
    writes.clear();
    await Future.wait(batch);
  }

  final writer = ChatLogWriter(
    kind: LoggedChat.messagesOnly,
    append: (entry) => writes.add(store.append(task.id, entry)),
  );
  late final AgentThread thread;
  thread = AgentThread(now: clock, onAdded: (event) => writer.write(thread.log, event));
  final app = c.read(pluginKernelProvider);
  final history = taskHistory(log);
  running.unfinished = WorkSteps.unfinished(history);
  final conversation = taskConversation(agent, line: line, history: history);
  final kernel = thread.open(app, conversation.profile, plugins: () => conversation.plugins);
  final mail = await remiMail(
    accounts: () => c.read(mailAccountsProvider.future),
    desk: () => c.read(mailDeskProvider),
  );
  final services = await taskServices(() => c.read(mcpServersProvider.future), () => c.read(mcpHubProvider));
  await warmHooks(app, agentPromptSession);
  final prompt = await sessionPrompt(kernel, taskPromptInput(directory, now, mail: mail != null));
  thread.restore([...pluginEvents(log), HistoryReplaced(now, history)]);
  // 用户在任务对话里没回答 Remi 的提问就走了：那次调用在这里收尾，否则带着调用、没有
  // 结果的回复后面接不了这一条。
  // 停在提问上的，上级转来的话就是回答。
  final asked = linked && message != null ? thread.pendingAsk(AskUserTool.toolName) : null;
  final last = thread.history.lastOrNull;
  // 接入了哪些外部服务，写在这段对话的第一条里（与主对话的 `<context>` 同一行字），Remi 才知道可以查。
  final opening = last == null && services.names.isNotEmpty ? '\n${serviceContext(services.names).block}' : '';
  final closing = [
    if (asked == null && last != null && last.role == ChatRole.assistant)
      for (final call in last.toolCalls)
        ChatMessage.tool(callId: call.id, content: encodeToolResult({'answer': null, 'note': '用户没有回答，这次是后台唤醒。'})),
  ];
  final auth = thread.auth = taskAuthSession(
    task: task,
    log: log,
    llm: llm,
    checkModel: c.read(checkModelFactoryProvider),
    store: c.read(authStoreProvider),
    authLog: c.read(authLogProvider),
    tasks: store,
    now: clock,
  );
  if (said != null) recordUserWords(auth.record, said);
  if (pressed != null) auth.confirmOnce(tool: pressed.tool, intent: pressed.intent);
  final heard = <UserWords>[];
  final words = [...task.instruction, ?said];
  final texts = [for (final w in words) w.text];
  final images = c.read(imageInputStoreProvider).support(llm);
  // 任务自己的 /work：后台每一遍与任务对话共用，这一遍跑完就关。
  final workspace = ChatWorkspace(
    shell: loadShell,
    workDir: store.workDir(task.id),
    filesDir: store.filesDir(task.id),
    apps: UserApps.sourceMounts,
    skills: prompt.skills,
  );
  // 结果以记录为准：用户撤销过的、直接发出来没有存成文件的，先照记录写回去。
  final before = linked ? await restoreResults(log, workspace) : const <String, TaskResult>{};

  /// 这一次交出去的、改过的结果，按路径。
  Future<Map<String, String>> changed() async => linked
      ? await changedResults(workspace, before, {for (final p in line.handed) if (isReadable(p)) fullPath(p)})
      : const {};

  // 记录里、结果里用过的编号不再发：标注才指得回原来的来源。
  final refs = RefTable();
  for (final m in history) {
    refs.skipPast(m.content);
  }
  for (final d in before.values) {
    refs.skipPast(d.text);
  }
  // 压缩掉的过程里用过的，页面上以前的结论还在标注它们。
  for (final e in log.whereType<TaskRunEntry>()) {
    refs.skipPast(e.sources.keys.join(' '));
  }
  final box = ToolBox(
    prompt.tools,
    deferred: [...prompt.deferred, ...services.tools],
    apps: miniAppSource(() => c.read(capabilityRegistryProvider)),
    authorization: auth,
    codeRuntime: loadCodeRuntime,
    kernel: kernel,
    context: ToolContext(
      data: c.read(assistantDataProvider)(l10n.campusMain),
      refs: refs,
      now: now,
      tasks: store,
      auth: auth.store,
      history: c.read(hallHistoryProvider),
      said: texts,
      words: words,
      outbox: linked ? line : null,
      mail: message == null ? null : mail,
      mailClosed: message == null && mail != null ? mailClosedOnWake : null,
      taskId: task.id,
      images: images,
      places: c.read(placeSourceProvider),
      amapClient: c.read(amapClientFactoryProvider),
      workspace: workspace,
    ),
  );
  thread
    ..add(WokenUp(now))
    ..add(asked == null
        ? QuestionPosted(now, ChatMessage.user('$block$opening'), before: closing)
        : QuestionPosted(now, ChatMessage.tool(callId: asked, content: block), answers: asked));

  // 主对话途中发来的：用户的原话，之后的工具也看得到。
  List<AgentMessage> incoming() {
    final messages = line.take();
    for (final m in messages) {
      running._heard(m);
      if (m.words case final said?) {
        heard.add(said);
        words.add(said);
        texts.add(said.text);
      }
    }
    return messages;
  }

  var results = const <String, String>{};
  try {
    await for (final event in thread.run(
      model: c.read(chatModelFactoryProvider)(llm),
      system: prompt.system,
      tools: box,
      cancelled: running._stopping.future,
      window: () => c.read(modelWindowsProvider).of(llm),
      restAt: message == null ? taskRestAt : null,
      withReasoning: llm.echoesReasoning,
      images: images,
      incoming: incoming,
    )) {
      // 登录态没了：后台这一遍到此为止，交给调用方提示重新登录（见 [TaskRunner.run]），
      // 不让 Remi 把「请重新登录」写成这次的结论。
      if (event case StepFinished(:final run)) {
        if (run.error case final SessionExpired expired) throw expired;
      }
      if (event case StepStarted(:final call)) {
        line.onStep(call.name);
      }
      thread.apply(event, retryable: box.retryable);
      if (event is StepFinished) running._results = await changed();
      running._show(() => thread.turns.last as ReplyTurn, soon: event is! AgentText && event is! AgentReasoning);
      if (event case AgentAsked(:final callId) when !linked) {
        // 后台没人回答：这次调用当场收尾，问题写给用户，用户在任务对话里回答。
        thread.add(MessagesCommitted(clock(), [
          ChatMessage.tool(
            callId: callId,
            content: encodeToolResult({'answer': null, 'note': '后台运行，用户不在。这个问题已作为这次的话通知用户，等用户在任务对话里回答。'}),
          ),
        ]));
      }
      await written();
      // 到这里，引起这一次的那条与途中取走的都存下了。
      if (event is AgentCommitted) {
        onSeen?.call();
        line.stored();
      }
    }
  } finally {
    // 停下的、出错的也记：接着办时还是同一份。
    results = await changed();
    final found = thread.turns.whereType<ReplyTurn>().lastOrNull?.items;
    await keepResults(store, task.id, before, results, at: clock(), found: found ?? const {});
    workspace.dispose();
    thread.close();
  }
  final reply = thread.turns.last as ReplyTurn;
  final records = [for (final (card, tool) in reply.toolCards) ?card.taskRecord(tool)];
  final ask = reply.ask;
  // 停下来问的，前面发的都是途中的。
  if (ask != null) line.flush();
  final conclusion = line.last();
  // 结果另有一份的，消息里又写的全文不要。
  final spoken = conclusion?.text ?? reply.text;
  final told = (results.isEmpty ? spoken : briefOf(spoken)).trim();
  final trace = reply.trace.where((t) => t is! StepView || t.run != null).toList();
  final work = workParts(l10n, trace, from: running.unfinished);
  final did = work.isEmpty ? stepLines(l10n, trace) : [for (final w in work) ...w.lines];
  return TaskRunResult(
    // 后台的回答作为通知发出：建议那一行（界面上的按钮）已经不在里面。
    text: stripCites(reply.text).trim(),
    written: told,
    sources: citedItems(told, reply.items),
    steps: [for (final s in did) (text: s.text, denied: s.denied)],
    work: [for (final w in work) (step: w.step, steps: w.lines.length)],
    calls: did.fold(0, (n, s) => n + s.count),
    took: clock().difference(now),
    cards: records,
    acted: records.where((r) => r is BookedRecord || r is DoneRecord).length,
    options: ask?.options,
    message: linked && ask != null ? ask.question : conclusion == null ? null : stripCites(told),
    // 能直接阅读的在页面上，不再当文件列出来。
    files: [for (final f in conclusion?.files ?? const <String>[]) if (!isReadable(f)) f],
    given: running.files,
    stopped: reply.status == ReplyStatus.stopped,
    result: results.values.firstOrNull,
    updates: line.updates,
    heard: heard,
  );
}
