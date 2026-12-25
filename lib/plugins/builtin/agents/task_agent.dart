/// 自动任务，与主对话启动、单独办一件事的 Remi（general）。两种办法一样，记录都存成一个任务，
/// 自动任务另有唤醒时机。
library;

import 'dart:async';
import 'dart:io' show File;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent_line.dart';
import '../../../agent/agents.dart';
import '../../../agent/attachments.dart' show freshFile;
import '../../../agent/tasks/task.dart';
import '../../../agent/results.dart' show StepsTopic;
import '../../../agent/tool.dart' show ToolUnavailable;
import '../../../agent/tools/todo.dart' show WorkSteps, activeStep;
import '../../../background/refresh.dart' show tellTaskFromChat;
import '../../../state/assistant.dart' show StepView, assistantClockProvider;
import '../../../state/dependencies.dart' show reminderSchedulerProvider;
import '../../../state/tasks.dart';
import '../../../ui/assistant/assistant_labels.dart' show stepDone;
import '../../../ui/assistant/child_looks.dart';
import '../../../ui/assistant/task_child.dart';
import '../../kernel.dart';

const _generalUse = '能用的工具和你一样，办理制作应用以外的各种事，如整理资料、翻阅大量邮件或通知、处理文件、写报告。';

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
          accept: _accept,
        ),
      ],
      // general 排在各种专门的 Agent 后面。
      order: 100,
    )
    ..contribute(childLooks, (_) => const [taskLook, generalLook]);

  DateTime _now() => _ref.read(assistantClockProvider)();

  /// 刚准备好、还没启动的那几件收到的文件。
  final _given = <String, List<String>>{};

  Future<String> _prepare(AgentRequest request) async {
    final store = _ref.read(taskStoreProvider);
    final now = _now();
    // 编号是毫秒数，同一刻启动几个的往后错开。
    var id = now.millisecondsSinceEpoch;
    while (await store.get('$id') != null) {
      id++;
    }
    // 文件交不过去时不启动。
    _given['$id'] = await _accept('$id', request.files);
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
        words: request.asked,
        files: _given.remove(record.subject) ?? const [],
      ),
    ),
  );

  /// 复制进它自己的 /files：原来那份还在主对话里。
  Future<List<String>> _accept(String subject, List<File> files) async {
    if (files.isEmpty) return const [];
    final folder = _ref.read(taskStoreProvider).filesDir(subject) ?? (throw const ToolUnavailable('现在不能交给它文件'));
    return [
      for (final file in files)
        '/files/${(await file.copy(freshFile(folder, file.uri.pathSegments.last).path)).uri.pathSegments.last}',
    ];
  }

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

  RunningTask? get _running => _ref.read(runningTasksProvider).find(subject);
  AgentLine? get _line => _running?.line;

  @override
  DateTime? get since => _line?.since;

  /// 停下来问的话在主对话里，任务自己不停在那里。
  @override
  String? get question => null;

  @override
  String? get step {
    final steps = _running?.reply?.steps.toList().reversed ?? const <StepView>[];
    final now = steps.where((s) => !s.speech && s.topic is! StepsTopic).firstOrNull;
    return activeStep(WorkSteps.stepsIn([for (final s in steps) s.call])) ??
        (now == null ? null : stepDone(_ref.read(reminderSchedulerProvider).l10n, now.topic));
  }

  @override
  bool stop() {
    final running = _running;
    running?.stop();
    return running != null;
  }

  @override
  Future<void> deliver(AgentMessage message, {required void Function() onSeen}) async {
    // 正好停下没看到、看到以后出错没办完的，再单独办一次。
    if (_line case final line? when await line.offer(message, onSeen: onSeen)) return;
    await tellTaskFromChat(_ref.container, subject, message, onSeen: onSeen);
    onSeen();
  }
}
