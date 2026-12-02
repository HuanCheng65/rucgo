/// 自动任务：存哪、设置（上课期间不通知、每日后台模型调用上限）、怎么跑。
///
/// 前台打开 App 时与后台每两小时各跑一遍（见 `background/refresh.dart`），两边用同一
/// 段 [runTasks]。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/chat.dart';
import '../agent/prompt.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_runner.dart';
import '../agent/tasks/task_store.dart';
import '../agent/tool.dart';
import '../agent/tools/campus_search.dart';
import '../agent/tools/format.dart';
import '../agent/sse.dart';
import '../l10n/l10n.dart';
import '../reminders/reminder_plan.dart' show scheduleClassCategory;
import 'assistant.dart';
import 'authorization.dart' show authStoreProvider;
import 'dependencies.dart';
import 'portal.dart';

/// 存在设置里的几项。
abstract final class TaskKeys {
  static const quietInClass = 'tasks.quietInClass';
  static const budget = 'tasks.budget';

  /// 今天用了几次：存成「2026-12-02 3」。
  static const used = 'tasks.used';

  static const all = {quietInClass, budget, used};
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
  const TaskSettings({required this.quietInClass, required this.budget, required this.usedToday});

  final bool quietInClass;
  final int budget;
  final int usedToday;
}

final taskSettingsProvider = NotifierProvider<TaskSettingsNotifier, TaskSettings>(TaskSettingsNotifier.new, name: 'taskSettings');

class TaskSettingsNotifier extends Notifier<TaskSettings> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  TaskSettings build() {
    final prefs = ref.watch(preferencesProvider);
    return TaskSettings(
      quietInClass: prefs.getBool(TaskKeys.quietInClass) ?? true,
      budget: prefs.getInt(TaskKeys.budget) ?? defaultTaskBudget,
      usedToday: PrefsTaskBudget(prefs).usedOn(DateTime.now()),
    );
  }

  Future<void> setQuietInClass(bool on) async {
    await _prefs.setBool(TaskKeys.quietInClass, on);
    state = TaskSettings(quietInClass: on, budget: state.budget, usedToday: state.usedToday);
  }

  Future<void> setBudget(int budget) async {
    if (!taskBudgets.contains(budget)) throw ArgumentError('$budget 不是可选的上限');
    await _prefs.setInt(TaskKeys.budget, budget);
    state = TaskSettings(quietInClass: state.quietInClass, budget: budget, usedToday: state.usedToday);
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
}

/// 自动任务的通知编号：2000000 起，与提醒的各段（到 900000 为止）分开。同一个任务的
/// 新通知盖掉旧的。
int taskNoticeId(String taskId) => 2000000 + (int.parse(taskId) ~/ 1000) % 1000000;

/// 跑一遍全部任务。[container] 是前台或后台的容器；[notify] 发通知（前后台各自的
/// 通知口子）。
Future<void> runTasks(
  ProviderContainer container, {
  required Future<void> Function(TaskNotice notice) notify,
  required L10n l10n,
}) async {
  final prefs = container.read(preferencesProvider);
  final store = container.read(taskStoreProvider);
  final directory = await container.read(siteDirectoryProvider.future);
  final data = container.read(assistantDataProvider)(l10n.campusMain);
  final clock = container.read(assistantClockProvider);
  final env = TaskEnv(
    store: store,
    // 授权设置要真的那份：后台交申请表前看须知确认过没有、事项经助手交过没有。
    context: () => ToolContext(data: data, refs: RefTable(), now: clock(), tasks: store, auth: container.read(authStoreProvider)),
    campusSearch: () => CampusSearchTool(directory: directory),
    notify: notify,
    budget: PrefsTaskBudget(prefs),
    review: (task, note) => _review(container, task, note),
    now: clock,
    l10n: l10n,
    classEnd: (at) => _classEnd(container, at),
    quietInClass: () => prefs.getBool(TaskKeys.quietInClass) ?? true,
  );
  await TaskRunner(env).runAll();
  container.invalidate(tasksProvider);
}

/// 这一刻在上课的话，那节课几点下课。课表取缓存（不为这个去取数）；取不到就当不在上课。
Future<DateTime?> _classEnd(ProviderContainer c, DateTime at) async {
  final outlook = c.read(scheduleOutlookProvider).value;
  if (outlook == null) return null;
  for (final day in outlook.days) {
    for (final e in day.events) {
      if (e.categoryId == scheduleClassCategory && !e.allDay && !at.isBefore(e.from) && at.isBefore(e.to)) {
        return e.to;
      }
    }
  }
  return null;
}

/// 由助手查看：用这个任务的对话（只留文字）加一段 `<task_run>` 问模型，只给只读工具。
/// 模型答 [silentMarker] 表示不值得说。
Future<String?> _review(ProviderContainer c, AgentTask task, String note) async {
  final settings = await c.read(assistantConfigProvider.future);
  if (!settings.llm.complete) throw StateError('助手的模型服务没有设置完整');
  final model = c.read(chatModelFactoryProvider)(settings.llm);
  final log = await c.read(taskStoreProvider).log(task.id);
  final history = <ChatMessage>[
    ChatMessage.system(systemPrompt(memory: false)),
    for (final m in taskHistory(log)) m,
    ChatMessage.user(note),
  ];
  final text = StringBuffer();
  await for (final delta in model.stream(history, const [], cancelled: Completer<void>().future)) {
    if (delta case TextDelta(text: final piece)) text.write(piece);
  }
  final reply = text.toString().trim();
  return reply.contains(silentMarker) ? null : reply;
}

/// 后台「由助手查看」时，助手认为不值得说就只回这个。
const silentMarker = '<no_notice/>';
