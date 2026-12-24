/// 自动任务，与主对话启动、单独办一件事的 Remi（general）。两种办法一样，记录都存成一个任务，
/// 自动任务另有唤醒时机。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent_line.dart';
import '../../../agent/agents.dart';
import '../../../agent/tasks/task.dart';
import '../../../background/refresh.dart' show tellTaskFromChat;
import '../../../state/assistant.dart' show assistantClockProvider;
import '../../../state/tasks.dart';
import '../../../ui/assistant/child_looks.dart';
import '../../../ui/assistant/task_child.dart';
import '../../kernel.dart';

const _generalUse = '办理需要很多步骤的事，能用的工具和你一样。适用于要翻阅大量内容、用户只需要结论的事，'
    '如找出这学期所有和报销有关的邮件。几步就能办完的自己办。';

class TaskAgentPlugin extends Plugin {
  TaskAgentPlugin(this._ref);

  final Ref _ref;

  @override
  String get id => 'remi.agent.task';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..contribute(
      agentTypes,
      (_) => [
        AgentType(id: taskKind, find: _find, active: () => _active(taskKind)),
        AgentType(
          id: generalKind,
          use: _generalUse,
          find: _find,
          active: () => _active(generalKind),
          prepare: _prepare,
          run: _run,
        ),
      ],
      // general 排在各种专门的 Agent 后面。
      order: 100,
    )
    ..contribute(childLooks, (_) => const [taskLook, generalLook]);

  DateTime _now() => _ref.read(assistantClockProvider)();

  Future<String> _prepare(AgentRequest request) async {
    final store = _ref.read(taskStoreProvider);
    final now = _now();
    // 编号是毫秒数，同一刻启动几个的往后错开。
    var id = now.millisecondsSinceEpoch;
    while (await store.get('$id') != null) {
      id++;
    }
    await store.put(
      AgentTask(
        id: '$id',
        name: request.name,
        created: now,
        wakes: const [],
        instruction: request.words,
        spawned: true,
        state: TaskState.ended,
      ),
    );
    return '$id';
  }

  void _run(AgentRecord record, AgentRequest request) => unawaited(
    tellTaskFromChat(
      _ref.container,
      record.subject,
      AgentMessage(
        from: record.parent,
        to: record.id,
        at: record.at,
        text: request.prompt,
        words: request.words.lastOrNull,
      ),
    ),
  );

  Future<RunningAgent?> _find(String id) async {
    final task = await _ref.read(taskStoreProvider).get(id);
    return task == null || task.state == TaskState.invalid ? null : _TaskAgent(_ref, task);
  }

  Iterable<RunningAgent> _active(String type) => [
    for (final running in _ref.read(runningTasksProvider).all)
      if (agentTypeOf(running.task) == type) _TaskAgent(_ref, running.task),
  ];
}

class _TaskAgent implements RunningAgent {
  const _TaskAgent(this._ref, this._task);

  final Ref _ref;
  final AgentTask _task;

  @override
  String get subject => _task.id;

  @override
  String get name => _task.name;

  AgentLine? get _line => _ref.read(runningTasksProvider).line(subject);

  @override
  DateTime? get since => _line?.since;

  /// 停下来问的话在主对话里，任务自己不停在那里。
  @override
  String? get question => null;

  @override
  Future<void> deliver(AgentMessage message, {required void Function() onSeen}) async {
    // 正好停下没看到、看到以后出错没办完的，再单独办一次。
    if (_line case final line? when await line.offer(message, onSeen: onSeen)) return;
    await tellTaskFromChat(_ref.container, subject, message, onSeen: onSeen);
    onSeen();
  }
}
