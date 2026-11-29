import 'dart:async';
import 'dart:convert';

import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';

/// 按剧本回话的模型：第 n 次请求回第 n 段。每次收到的消息都记下来。
class ScriptedModel implements ChatModel {
  ScriptedModel(this.script);

  final List<List<ChatDelta>> script;
  final requests = <List<ChatMessage>>[];

  /// 给了就在第一段正文（或 [holdWhen] 认的那种）之后停住，等它完成再往下。
  Completer<void>? hold;
  bool Function(ChatDelta) holdWhen = (d) => d is TextDelta;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools, {required Future<void> cancelled}) async* {
    requests.add([...messages]);
    final turn = script[requests.length - 1];
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    for (final delta in turn) {
      if (stopped) throw const ChatCancelled();
      yield delta;
      if (hold case final Completer<void> h when holdWhen(delta)) {
        await Future.any([h.future, cancelled]);
        if (stopped) throw const ChatCancelled();
      }
    }
  }
}

TurnEnd calls(List<(String, String, Map<String, Object?>)> list) => TurnEnd(
      toolCalls: [for (final (id, name, args) in list) ToolCall(id: id, name: name, arguments: jsonEncode(args))],
      finishReason: 'tool_calls',
    );

const done = TurnEnd(toolCalls: [], finishReason: 'stop');

