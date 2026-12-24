/// 用户在主对话里对一件单独办的事说了话：转给它，由它带着原来的上下文接着办。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/children.dart';
import '../../../agent/results.dart';
import '../../../agent/tasks/task.dart';
import '../../../agent/tool.dart';
import '../../../background/refresh.dart' show tellTaskFromChat;
import '../../../miniapp/builder/build_job.dart';
import '../../../miniapp/user_apps.dart';
import '../../../state/assistant.dart';
import '../../../state/chat_log.dart';
import '../../../state/tasks.dart';

class PassOnTool extends AgentTool {
  const PassOnTool(this.line);

  final ChildLine line;

  @override
  String get name => 'pass_on';

  @override
  String get description => '''
把用户这一句话转给自动任务或制作中的应用，由它接着办理。用于回答它的问题、修改它办好的事、让它接着做，如「换到 16:00」「改成 30」「继续」。
- App 会附上用户这句话的原文，不需要复述。
- 办理在后台进行，办完后另行告诉用户。调用后只用一句话回应，不要说已经办好。
- 修改自动任务以后什么时候运行、按什么要求运行，用管理自动任务的工具，不用这个。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'to': {'type': 'string', 'description': '转给哪一件：你发给用户的那条后面写的编号，如 task:123、build:p_abc'},
          'note': {
            'type': 'string',
            'description': '用户的话单独看不明白时，写明指的是什么，如「那个」是哪一段预约。不写用户没有说过的要求',
          },
        },
        'required': ['to'],
      };

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const PassOnTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final words = context.words.lastOrNull ?? (throw const ToolUnavailable('没有可以转的话'));
    final name = await line.send(args.string('to')?.trim() ?? '', words: words, note: args.string('note') ?? '');
    return ToolOutput(data: {'passed_to': name, 'note': '已转给「$name」，正在办理，办完后会另行告诉用户。'});
  }
}

class ChatChildLine implements ChildLine {
  const ChatChildLine(this._ref);

  final Ref _ref;

  @override
  Future<String> send(String to, {required UserWords words, String note = ''}) async {
    final (kind, id) = switch (to.split(':')) {
      ['task', final id] => (ChildKind.task, id),
      ['build', final id] => (ChildKind.build, id),
      _ => throw const ToolArgumentError('to 写成 task:编号 或 build:编号'),
    };
    final said = UserWords(text: words.text, at: words.at, question: words.question ?? _asked(kind, id, words.at));
    switch (kind) {
      case ChildKind.task:
        final task = await _ref.read(taskStoreProvider).get(id);
        if (task == null || task.state == TaskState.invalid) throw ToolArgumentError('没有编号为 $id 的自动任务');
        unawaited(tellTaskFromChat(_ref.container, id, said, note: note));
        return task.name;
      case ChildKind.build:
        final jobs = _ref.read(buildJobsProvider);
        // 不认识的编号不去建一个空项目出来。
        if (jobs.find(id) == null && !await UserApps.hasProject(id)) throw ToolArgumentError('没有编号为 $id 的制作');
        final job = await jobs.open(id);
        unawaited(job.tell(said, note: note));
        return job.name;
    }
  }

  /// 它最近一次在这段对话里问了用户、还没有转过回答：这句话回答的就是那个问题。
  String? _asked(ChildKind kind, String id, DateTime at) {
    for (final e in _ref.read(assistantChatProvider.notifier).events.reversed) {
      if (e is! MessagePosted) continue;
      final part = e.children.where((c) => c.kind == kind && c.id == id).firstOrNull;
      if (part == null) continue;
      return part.outcome == ChildOutcome.asking ? e.text : null;
    }
    return null;
  }
}
