import 'dart:async';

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
  const AgentCommitted(this.messages, {this.usage});

  final List<ChatMessage> messages;

  /// 产生 `messages.first`（模型的那条回复）的那次请求，服务端报的用量；没报为空。
  /// 它的 [TokenUsage.total] 就是到这条回复为止的历史有多长。
  final TokenUsage? usage;
}

/// 这一问进行中因为超长被拒，历史已经压缩过：对话历史整个换成 [history]（不含系
/// 统提示），之后的 [AgentCommitted] 接在它后面。
class AgentCompacted extends AgentEvent {
  const AgentCompacted(this.history);

  final List<ChatMessage> history;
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
  AgentLoop({required this.model, required this.tools, this.maxRounds = 8, this.compact});

  final ChatModel model;
  final ToolBox tools;
  final int maxRounds;

  /// 一轮请求因为超长被拒时，把历史（不含系统提示）压缩成新的历史，见
  /// `compactHistory`；没有可压的返回空。不给就不重试。
  final Future<List<ChatMessage>?> Function(List<ChatMessage> history, Future<void> cancelled)? compact;

  /// [history] 是到这一问为止的全部消息（含系统提示与刚问的那句）。
  ///
  /// 模型或网络出错时流以那个错误结束；在那之前定下来的轮次已经通过
  /// [AgentCommitted] 交出去了。
  Stream<AgentEvent> run(List<ChatMessage> history, {required Future<void> cancelled}) async* {
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    final working = [...history];
    // 超长时压缩后重发，一问只重试一次。
    var compacted = false;
    for (var round = 0; round < maxRounds; round++) {
      final text = StringBuffer();
      // 推理过程交给界面显示，也留进历史，按服务的要求发回去。
      final reasoning = StringBuffer();
      var thinking = false;
      var received = false;
      TurnEnd? end;
      try {
        await for (final delta in model.stream(working, tools.specs, cancelled: cancelled)) {
          received = true;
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
      } on LlmError catch (error) {
        // 这一轮还什么都没收到就因超长被拒：压缩以后重发这一轮。已经收到了东西（界面
        // 上有了字）的不重发，照常报错。
        final compact = this.compact;
        if (!error.contextOverflow || received || compacted || compact == null) rethrow;
        compacted = true;
        final List<ChatMessage>? shorter;
        try {
          shorter = await compact(working.skip(1).toList(), cancelled);
        } on ChatCancelled {
          yield const AgentFinished(stopped: true);
          return;
        }
        if (shorter == null) rethrow;
        working
          ..removeRange(1, working.length)
          ..addAll(shorter);
        yield AgentCompacted(shorter);
        round--;
        continue;
      }
      if (end == null) throw const LlmError('模型服务的回复没有结束就断开了');

      final calls = end.toolCalls;
      if (calls.isEmpty) {
        yield AgentCommitted([ChatMessage.assistant(text.toString(), reasoning: reasoning.toString())], usage: end.usage);
        yield const AgentFinished();
        return;
      }

      // 单独一个 ask_user：停下来等用户。这条带着调用、还没有结果的回复先记进历史，
      // 用户回答时由对话补上结果（见 AssistantChat.send），之前不会再发请求。参数不
      // 对的照常执行，由工具把错误报回模型。
      if (calls case [final ToolCall ask] when ask.name == AskUserTool.toolName) {
        final asked = _readAsk(ask);
        if (asked != null) {
          yield AgentCommitted(
            [ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString())],
            usage: end.usage,
          );
          yield AgentAsked(callId: ask.id, question: asked.question, options: asked.options);
          yield const AgentFinished();
          return;
        }
      }

      // 同一个只读工具、参数规范化后一样的几次调用只执行第一次，其余的复用它的结果：
      // 模型拿不准参数的写法时会换着写各调一次。每个调用编号照样有结果发回去，界面上
      // 只出一步、一张卡。写操作每次都是一件事，不合并。规范化可能要取数，只在同一个
      // 工具这一轮被调了不止一次时做。
      final sameAs = <String, String>{};
      final firsts = <String, String>{};
      for (final call in calls) {
        if (!tools.readOnly(call) || calls.where((c) => c.name == call.name).length < 2) continue;
        final key = await tools.callKey(call);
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
      yield AgentCommitted(committed, usage: end.usage);
    }
    yield const AgentFinished(roundLimit: true);
  }
}

({String question, List<String> options})? _readAsk(ToolCall call) {
  final args = ToolArgs.parse(call.arguments);
  if (args.invalid != null) return null;
  try {
    return AskUserTool.read(args);
  } on ToolArgumentError {
    return null;
  }
}
