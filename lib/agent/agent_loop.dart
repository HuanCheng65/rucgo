import 'dart:async';
import 'dart:convert';

import 'chat.dart';
import 'llm_client.dart';
import 'results.dart';
import 'sse.dart';
import 'tool.dart';
import 'tools/ask_user.dart';

/// 对话循环交给界面的事件。
sealed class AgentEvent {
  const AgentEvent();
}

/// 模型说的一小段话。
class AgentText extends AgentEvent {
  const AgentText(this.text);

  final String text;
}

/// 模型想的一小段（思考模式的推理过程）。
class AgentReasoning extends AgentEvent {
  const AgentReasoning(this.text);

  final String text;
}

/// 这一轮的推理过程结束了：模型开始说话或写工具调用，或者这一轮结束。
class AgentThoughtEnded extends AgentEvent {
  const AgentThoughtEnded();
}

/// 开始一次工具调用。
class StepStarted extends AgentEvent {
  const StepStarted(this.call, this.topic);

  /// 模型要的那次调用，原样留着：结果没取到时界面上能拿它重试。
  final ToolCall call;
  final StepTopic topic;

  String get callId => call.id;
}

/// 一次工具调用完成。
class StepFinished extends AgentEvent {
  const StepFinished(this.callId, this.run);

  final String callId;
  final ToolRun run;
}

/// 这几条消息定下来了，记进对话历史。
class AgentCommitted extends AgentEvent {
  const AgentCommitted(this.messages);

  final List<ChatMessage> messages;
}

/// 模型问了用户一个问题（`ask_user`），等用户回答。这一问到此停下；用户的回答作为
/// 这次调用的结果，随下一次请求发回去。
class AgentAsked extends AgentEvent {
  const AgentAsked({required this.callId, required this.question, required this.options});

  final String callId;
  final String question;
  final List<String> options;
}

/// 这一问结束。
class AgentFinished extends AgentEvent {
  const AgentFinished({this.stopped = false, this.roundLimit = false});

  /// 用户按了停止。
  final bool stopped;

  /// 用满了轮数还在调工具。
  final bool roundLimit;
}

/// 一问一答的循环：模型要调工具就调，把结果作为 `role: tool` 发回去，直到它给出
/// 最终的回复，或者用满 [maxRounds] 轮。
///
/// 同一轮里的几个调用并行执行，同一站点的由 [ToolBox] 排队。
class AgentLoop {
  AgentLoop({required this.model, required this.tools, this.maxRounds = 8});

  final ChatModel model;
  final ToolBox tools;
  final int maxRounds;

  /// [history] 是到这一问为止的全部消息（含系统提示与刚问的那句）。
  ///
  /// 模型或网络出错时流以那个错误结束；在那之前定下来的轮次已经通过
  /// [AgentCommitted] 交出去了。
  Stream<AgentEvent> run(List<ChatMessage> history, {required Future<void> cancelled}) async* {
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    final working = [...history];
    for (var round = 0; round < maxRounds; round++) {
      final text = StringBuffer();
      // 推理过程交给界面显示，也留进历史，按服务的要求发回去。
      final reasoning = StringBuffer();
      var thinking = false;
      TurnEnd? end;
      try {
        await for (final delta in model.stream(working, tools.specs, cancelled: cancelled)) {
          if (thinking && delta is! ReasoningDelta) {
            thinking = false;
            yield const AgentThoughtEnded();
          }
          switch (delta) {
            case TextDelta(text: final piece):
              text.write(piece);
              yield AgentText(piece);
            case ReasoningDelta(text: final piece):
              reasoning.write(piece);
              thinking = true;
              yield AgentReasoning(piece);
            case ToolCallsBegun():
              break;
            case TurnEnd():
              end = delta;
          }
        }
      } on ChatCancelled {
        // 停在半句话上：已经显示出来的那半句留在历史里，下一问时模型知道自己说到哪了。
        if (text.isNotEmpty) {
          yield AgentCommitted([ChatMessage.assistant(text.toString(), reasoning: reasoning.toString())]);
        }
        yield const AgentFinished(stopped: true);
        return;
      }
      if (end == null) throw const LlmError('模型服务的回复没有结束就断开了');

      final calls = end.toolCalls;
      if (calls.isEmpty) {
        yield AgentCommitted([ChatMessage.assistant(text.toString(), reasoning: reasoning.toString())]);
        yield const AgentFinished();
        return;
      }

      // 单独一个 ask_user：停下来等用户。这条带着调用、还没有结果的回复先记进历史，
      // 用户回答时由对话补上结果（见 AssistantChat.send），之前不会再发请求。参数不
      // 对的照常执行，由工具把错误报回模型。
      if (calls case [final ToolCall ask] when ask.name == AskUserTool.toolName) {
        final asked = _readAsk(ask);
        if (asked != null) {
          yield AgentCommitted([ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString())]);
          yield AgentAsked(callId: ask.id, question: asked.question, options: asked.options);
          yield const AgentFinished();
          return;
        }
      }

      // 同一个只读工具、参数规范化后一样的几次调用只执行第一次，其余的复用它的结果：
      // 模型拿不准参数的写法时会换着写各调一次。每个调用编号照样有结果发回去，界面上
      // 只出一步、一张卡。写操作每次都是一件事，不合并。
      final sameAs = <String, String>{};
      final firsts = <String, String>{};
      for (final call in calls) {
        if (!tools.readOnly(call)) continue;
        final key = '${call.name} ${_canonical(call.arguments)}';
        final first = firsts[key];
        if (first == null) {
          firsts[key] = call.id;
        } else {
          sameAs[call.id] = first;
        }
      }
      final unique = [for (final call in calls) if (!sameAs.containsKey(call.id)) call];

      for (final call in unique) {
        yield StepStarted(call, tools.topic(call));
      }
      final finished = StreamController<StepFinished>();
      final runs = <String, ToolRun>{};
      final all = Future.wait([
        for (final call in unique)
          tools.run(call).then((run) {
            runs[call.id] = run;
            if (!finished.isClosed) finished.add(StepFinished(call.id, run));
          }),
      ]);
      unawaited(Future.any([all, cancelled]).whenComplete(finished.close));
      yield* finished.stream;

      if (stopped) {
        // 带着工具调用、却没有对应结果的那条回复不能留：下一次请求会被服务端以 400
        // 拒绝。说过的话照样留下。
        if (text.isNotEmpty) {
          yield AgentCommitted([ChatMessage.assistant(text.toString(), reasoning: reasoning.toString())]);
        }
        yield const AgentFinished(stopped: true);
        return;
      }
      final committed = [
        ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString()),
        for (final call in calls) ChatMessage.tool(callId: call.id, content: runs[sameAs[call.id] ?? call.id]!.content),
      ];
      working.addAll(committed);
      yield AgentCommitted(committed);
    }
    yield const AgentFinished(roundLimit: true);
  }
}

/// 调用参数的规范写法：去掉空值（null、空串、空数组、空对象），键排序，字符串去首尾
/// 空白。解析不了的原样比。
String _canonical(String arguments) {
  Object? clean(Object? v) => switch (v) {
        final Map<String, dynamic> m => {
            for (final k in m.keys.toList()..sort())
              if (clean(m[k]) case final c? when !_empty(c)) k: c,
          },
        final List<dynamic> l => [for (final e in l) clean(e)],
        final String s => s.trim(),
        _ => v,
      };
  try {
    return jsonEncode(clean(jsonDecode(arguments.trim().isEmpty ? '{}' : arguments)));
  } on FormatException {
    return arguments;
  }
}

bool _empty(Object v) => switch (v) {
      final String s => s.isEmpty,
      final List<dynamic> l => l.isEmpty,
      final Map<dynamic, dynamic> m => m.isEmpty,
      _ => false,
    };

({String question, List<String> options})? _readAsk(ToolCall call) {
  final args = ToolArgs.parse(call.arguments);
  if (args.invalid != null) return null;
  try {
    return AskUserTool.read(args);
  } on ToolArgumentError {
    return null;
  }
}
