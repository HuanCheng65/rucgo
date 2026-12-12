/// 写应用的制作会话：单独的一段对话，系统提示词与工具整场不变（前缀缓存），模型调工具
/// 写代码，直到 finish 通过、问用户（ask）或者说完话停下。
///
/// 与 Remi 的对话循环分开：工具结果是给模型看的纯文字（代码不该编成 JSON 字符串），也
/// 不过授权关（制作时会改东西的能力一律被拦下，装应用要用户自己点）。
library;

import 'dart:async';
import 'dart:convert';

import '../../agent/chat.dart';
import '../../agent/llm_client.dart';
import '../../agent/sse.dart';
import 'tools.dart';

sealed class BuildEvent {
  const BuildEvent();
}

/// 模型说的一小段话。
class BuildText extends BuildEvent {
  const BuildText(this.text);
  final String text;
}

/// 模型想的一小段。
class BuildThinking extends BuildEvent {
  const BuildThinking(this.text);
  final String text;
}

/// 开始一次工具调用。[title] 是给用户看的一行，如「运行 rucgo check」。
class BuildStepStarted extends BuildEvent {
  const BuildStepStarted(this.id, this.tool, this.title);
  final String id;
  final String tool;
  final String title;
}

class BuildStepFinished extends BuildEvent {
  const BuildStepFinished(this.id, this.result);
  final String id;
  final BuildToolResult result;
}

/// 清单换了。
class BuildTodos extends BuildEvent {
  const BuildTodos(this.items);
  final List<BuildTodo> items;
}

/// 模型问用户，停下来等 [BuildSession.send] 交回答。
class BuildAsked extends BuildEvent {
  const BuildAsked(this.question, this.options);
  final String question;
  final List<String> options;
}

/// 交付了一版。
class BuildDelivered extends BuildEvent {
  const BuildDelivered(this.version, this.summary);
  final int version;
  final String summary;
}

/// 这一轮结束（等用户说话）。
class BuildIdle extends BuildEvent {
  const BuildIdle({this.stopped = false, this.error});
  final bool stopped;
  final String? error;
}

class BuildSession {
  BuildSession({required this.model, required this.tools, required String system, this.maxRounds = 120})
      : _history = [ChatMessage.system(system)];

  final ChatModel model;
  final BuildTools tools;

  /// 一次 [send] 里最多调几轮工具。到了就停下，等用户说继续。
  final int maxRounds;

  final List<ChatMessage> _history;

  /// 待回答的 ask 调用。
  String? _pendingAsk;

  List<BuildTodo> todos = const [];

  /// 到目前为止的对话（含系统提示词）。
  List<ChatMessage> get history => List.unmodifiable(_history);

  /// 用户说一句话（或回答 ask），跑到模型停下为止。
  Stream<BuildEvent> send(String text, {required Future<void> cancelled}) async* {
    final ask = _pendingAsk;
    if (ask != null) {
      _pendingAsk = null;
      _history.add(ChatMessage.tool(callId: ask, content: '用户回答：$text'));
    } else {
      _history.add(ChatMessage.user(text));
    }
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    for (var round = 0; round < maxRounds; round++) {
      final reply = StringBuffer();
      final thought = StringBuffer();
      TurnEnd? end;
      try {
        await for (final d in model.stream(_history, BuildTools.specs, cancelled: cancelled)) {
          switch (d) {
            case TextDelta(:final text):
              reply.write(text);
              yield BuildText(text);
            case ReasoningDelta(:final text):
              thought.write(text);
              yield BuildThinking(text);
            case ToolCallsBegun():
              break;
            case TurnEnd():
              end = d;
          }
        }
      } on ChatCancelled {
        if (reply.isNotEmpty) _history.add(ChatMessage.assistant(reply.toString(), reasoning: thought.toString()));
        yield const BuildIdle(stopped: true);
        return;
      } on LlmError catch (e) {
        yield BuildIdle(error: e.message);
        return;
      }
      if (end == null) {
        yield const BuildIdle(error: '模型服务的回复没有结束就断开了');
        return;
      }
      final calls = end.toolCalls;
      _history.add(ChatMessage.assistant(reply.toString(), toolCalls: calls, reasoning: thought.toString()));
      if (calls.isEmpty) {
        yield const BuildIdle();
        return;
      }

      var finished = false;
      for (final (i, call) in calls.indexed) {
        final args = _args(call.arguments);
        // ask：停下等用户。同一轮里排在它后面的调用不执行，各回一句。
        if (call.name == BuildTools.askName && args != null) {
          final question = args['question'];
          final options = args['options'];
          if (question is String && question.trim().isNotEmpty) {
            for (final rest in calls.skip(i + 1)) {
              _history.add(ChatMessage.tool(callId: rest.id, content: '未执行：先等用户回答上面的问题。'));
            }
            _pendingAsk = call.id;
            yield BuildAsked(question.trim(), [
              if (options is List)
                for (final o in options)
                  if (o is String && o.trim().isNotEmpty) o.trim(),
            ]);
            yield const BuildIdle();
            return;
          }
        }
        yield BuildStepStarted(call.id, call.name, stepTitle(call.name, args));
        final BuildToolResult result;
        if (stopped) {
          result = const BuildToolResult('用户按了停止，没有执行。', ok: false);
        } else if (args == null) {
          result = const BuildToolResult('参数不是合法的 JSON 对象，请按工具的参数格式重新调用。', ok: false);
        } else if (call.name == BuildTools.askName) {
          result = const BuildToolResult('ask 要有 question（一句话）和 options（2 到 4 个选项）。', ok: false);
        } else {
          result = await tools.run(call.name, args);
        }
        if (result.todos case final List<BuildTodo> list) {
          todos = list;
          yield BuildTodos(list);
        }
        _history.add(ChatMessage.tool(callId: call.id, content: result.text));
        yield BuildStepFinished(call.id, result);
        if (result.finished case final v?) {
          finished = true;
          yield BuildDelivered(v.number, v.note);
        }
      }
      if (stopped) {
        yield const BuildIdle(stopped: true);
        return;
      }
      if (finished) {
        yield const BuildIdle();
        return;
      }
    }
    yield BuildIdle(error: '已经连续调用了 $maxRounds 轮工具，先停一下。说「继续」接着做。');
  }

  static Map<String, Object?>? _args(String raw) {
    try {
      final v = jsonDecode(raw.trim().isEmpty ? '{}' : raw);
      return v is Map<String, Object?> ? v : null;
    } on FormatException {
      return null;
    }
  }

  /// 过程行上的一句话。
  static String stepTitle(String tool, Map<String, Object?>? a) {
    String s(String k) => switch (a?[k]) {
          final String v => v.replaceFirst(RegExp(r'^/app/'), ''),
          _ => '',
        };
    return switch (tool) {
      BuildTools.readName => '读取 ${s('path')}',
      BuildTools.writeName => '写入 ${s('path')}',
      BuildTools.editName => '修改 ${s('path')}',
      BuildTools.bashName => switch (s('command')) {
          final c when c.startsWith('rucgo check') => '检查并试画首页',
          final c when c.startsWith('rucgo test') => '运行测试',
          final c when c.startsWith('rucgo run') => '试运行 ${c.substring(9).trim()}',
          final c => '运行 ${c.length > 40 ? '${c.substring(0, 39)}…' : c}',
        },
      BuildTools.todoName => '更新步骤',
      BuildTools.finishName => '交付',
      _ => tool,
    };
  }
}
