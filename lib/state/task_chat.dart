/// 任务页上的对话：从任务记录里读出来，再办一次就重新读。话由办它的 Agent 收，见 `tasks.dart`。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/actions.dart';
import '../agent/hall_filling.dart';
import '../agent/results.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tool.dart';
import '../l10n/l10n.dart';
import 'assistant.dart';
import 'authorization.dart';
import 'chat_log.dart' show MessagePosted, actionsOf;
import 'hall_history.dart';
import 'places.dart';
import 'tasks.dart';

@immutable
sealed class TaskTurn {
  const TaskTurn();

  DateTime get at;
}

/// 办的一次，与它放出的卡片。
class TaskRunTurn extends TaskTurn {
  const TaskRunTurn(this.entry, this.cards);

  final TaskRunEntry entry;
  final List<AssistantCard> cards;

  @override
  DateTime get at => entry.at;
}

/// 以前的版本里，用户在任务对话里问的一句与回答。
class TaskAskTurn extends TaskTurn {
  const TaskAskTurn(this.entry);

  final TaskAskEntry entry;

  @override
  DateTime get at => entry.at;
}

final taskChatProvider = NotifierProvider.family<TaskChat, List<TaskTurn>, String>(TaskChat.new, name: 'taskChat');

class TaskChat extends Notifier<List<TaskTurn>> {
  TaskChat(this.task);

  final String task;

  Future<void>? _loading;
  bool _loaded = false;
  RefTable _refs = RefTable();

  /// 卡片里打开着的申请表。
  HallFillings _fillings = HallFillings();

  @override
  List<TaskTurn> build() {
    ref.onDispose(() => _fillings.dispose());
    return const [];
  }

  /// 从记录读出各次。每次打开都调：读过以后又办了几次的，重新读。
  Future<void> load(L10n l10n) {
    final before = _loading;
    return _loading = () async {
      await before;
      await _load(l10n);
    }();
  }

  Future<void> _load(L10n l10n) async {
    final store = ref.read(taskStoreProvider);
    final found = await store.get(task) ?? (throw StateError('没有编号为 $task 的任务'));
    // 旧格式任务的记录读不懂。
    if (found.state == TaskState.invalid) return;
    final log = await store.log(task);
    final turns = [for (final e in log) if (e is TaskRunEntry || e is TaskAskEntry) e];
    if (_loaded && turns.length == state.length) return;
    _fillings.dispose();
    _fillings = HallFillings();
    _refs = RefTable();
    final context = ToolContext(
      data: ref.read(assistantDataProvider)(l10n.campusMain),
      refs: _refs,
      now: ref.read(assistantClockProvider)(),
      tasks: store,
      fillings: _fillings,
      auth: ProviderAuthStore(ref),
      history: ref.read(hallHistoryProvider),
      taskId: task,
      places: ref.read(placeSourceProvider),
      amapClient: ref.read(amapClientFactoryProvider),
    );
    final outcomes = {for (final e in log) if (e is TaskCardEntry) (e.of, e.index): e.outcome};
    final read = <TaskTurn>[];
    for (final e in turns) {
      switch (e) {
        case TaskRunEntry(:final cards):
          final rebuilt = [
            for (final (i, record) in cards.indexed)
              await rebuildCard(record,
                  task: found, of: e.at, index: i, store: store, context: context, outcome: outcomes[(e.at, i)], l10n: l10n),
          ];
          rebuilt.forEach(_hook);
          read.add(TaskRunTurn(e, rebuilt));
        case TaskAskEntry():
          read.add(TaskAskTurn(e));
        case _:
          break;
      }
    }
    if (!ref.mounted) return;
    _loaded = true;
    state = read;
  }

  void _hook(AssistantCard card) {
    for (final action in actionsOf(card)) {
      action.onActed = (acted) => _acted(action, acted);
    }
  }

  /// 卡片上的一步做成了：记进任务记录，下次办的时候核对得到。
  void _acted(CardAction action, CardActed acted) {
    if (acted.kind != CardActionKind.declined && acted.kind != CardActionKind.declare) {
      final done = TaskDoneEntry(ref.read(assistantClockProvider)(), acted.done ?? acted.modelNote);
      unawaited(ref.read(taskStoreProvider).append(task, done));
    }
    if (action case ResultingAction(:final ToolOutput result)) result.cards.forEach(_hook);
    // 这张卡在主对话里也看得到、多半就是在那里按的：主对话的模型也要知道。
    final main = ref.read(assistantChatProvider.notifier);
    final shown = main.events.whereType<MessagePosted>().any((m) => m.text.isNotEmpty && m.children.any((c) => c.id == task));
    if (shown) main.note(acted.modelNote);
  }
}
