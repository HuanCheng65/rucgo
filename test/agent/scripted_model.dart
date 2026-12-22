import 'dart:async';
import 'dart:convert';

import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';

/// 按剧本回话的模型：第 n 次请求回第 n 段。每次收到的消息都记下来。
class ScriptedModel implements ChatModel {
  ScriptedModel(this.script);

  final List<List<ChatDelta>> script;
  var _rejected = 0;
  final requests = <List<ChatMessage>>[];

  /// 每次请求带的工具数与 `tool_choice`，与 [requests] 一一对应。
  final toolCounts = <int>[];
  final toolChoices = <Object?>[];

  /// 每次请求带的工具名。
  final toolNames = <List<String>>[];

  /// 这几次请求（从 0 数）一上来就因超长被拒，不消耗剧本。
  final overflowAt = <int>{};

  /// 这几次请求（从 0 数）发出第一段以后连接断开，抛出给的错误，不消耗剧本。
  final cutAt = <int, Object>{};

  /// 为真时带图的请求一上来就以 400 被拒（看不了图的模型），不消耗剧本。
  bool rejectsImages = false;

  /// 每次请求的 response_format。
  final formats = <ResponseFormat?>[];

  /// 给了就按它拒绝某些请求（400，不占剧本里的一轮）：模拟不支持某种结构化输出的服务。
  bool Function(ResponseFormat? format, List<ToolSpec> tools)? rejectFormat;

  /// 给了就在第一段正文（或 [holdWhen] 认的那种）之后停住，等它完成再往下。
  Completer<void>? hold;
  bool Function(ChatDelta) holdWhen = (d) => d is TextDelta;

  @override
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  }) async* {
    formats.add(format);
    if (rejectFormat?.call(format, tools) ?? false) {
      _rejected++;
      requests.add([...messages]);
      toolCounts.add(tools.length);
      toolNames.add([for (final t in tools) t.name]);
      toolChoices.add(toolChoice);
      throw const LlmError('response_format is not supported', status: 400);
    }
    requests.add([...messages]);
    toolCounts.add(tools.length);
    toolNames.add([for (final t in tools) t.name]);
    toolChoices.add(toolChoice);
    if (overflowAt.contains(requests.length - 1)) {
      throw const LlmError('too long', code: 'context_length_exceeded');
    }
    if (rejectsImages && messages.any((m) => m.images > 0)) {
      _rejected++;
      throw const LlmError('unknown variant `image_url`, expected `text`', status: 400);
    }
    final index = requests.length - 1;
    final turn = script[index -
        _rejected -
        overflowAt.where((i) => i < index).length -
        cutAt.keys.where((i) => i < index).length];
    if (cutAt[index] case final error?) {
      yield turn.first;
      throw error;
    }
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

