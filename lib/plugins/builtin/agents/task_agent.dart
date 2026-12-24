/// 自动任务，作为主对话能交办的一种 Agent。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/child_run.dart';
import '../../../agent/children.dart';
import '../../../agent/tasks/task.dart';
import '../../../background/refresh.dart' show tellTaskFromChat;
import '../../../state/tasks.dart';
import '../../../ui/assistant/child_looks.dart';
import '../../../ui/assistant/task_child.dart';
import '../../kernel.dart';

class TaskAgentPlugin extends Plugin {
  TaskAgentPlugin(this._ref);

  final Ref _ref;

  @override
  String get id => 'remi.agent.task';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..contribute(agentKinds, (_) => [AgentKind(id: taskKind, label: '自动任务', find: _find, active: _active)])
    ..contribute(childLooks, (_) => const [taskLook]);

  Future<ChildAgent?> _find(String id) async {
    final task = await _ref.read(taskStoreProvider).get(id);
    return task == null || task.state == TaskState.invalid ? null : _TaskAgent(_ref, id, task.name);
  }

  Iterable<ChildAgent> _active() => [
    for (final MapEntry(key: id, value: task) in _ref.read(runningTasksProvider).entries) _TaskAgent(_ref, id, task.name),
  ];
}

class _TaskAgent implements ChildAgent {
  const _TaskAgent(this._ref, this.id, this.name);

  final Ref _ref;

  @override
  final String id;

  @override
  final String name;

  ChildRun? get _run => _ref.read(runningTasksProvider)[id]?.run;

  @override
  DateTime? get since => _run?.since;

  @override
  String? get step => _run?.step;

  /// 停下来问的话在主对话里，任务自己不停在那里。
  @override
  String? get question => null;

  @override
  Future<void> deliver(MainMessage message, {required void Function() onSeen}) async {
    // 正好停下没看到、看到以后出错没办完的，再单独办一次。
    if (_run case final run? when await run.offer(message, onSeen: onSeen)) return;
    await tellTaskFromChat(_ref.container, id, message, onSeen: onSeen);
    onSeen();
  }
}
