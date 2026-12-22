import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'chat.dart';
import 'context_budget.dart';
import 'llm_client.dart';
import 'results.dart';
import 'sse.dart';
import 'tool.dart';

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

/// 这一轮要的调用一个都没有执行（见 [AgentLimit.repeated]）。这一轮先说的话不是回
/// 答，与 [StepStarted] 时一样挪进过程。
class AgentRoundSkipped extends AgentEvent {
  const AgentRoundSkipped();
}

/// 这一轮的连接断了（息屏后系统掐网、信号不好、服务端临时出错）：这一轮已经显示的话作废，
/// 等 [delay] 后重发这一轮。之前定下来的轮次都在历史里，不受影响。
class AgentRetrying extends AgentEvent {
  const AgentRetrying({required this.attempt, required this.delay});

  /// 第几次重发，从 1 起。
  final int attempt;
  final Duration delay;
}

/// 网络断了、超时、服务端临时出错（429、5xx）这类重发一次可能就好的错误。
bool transientError(Object error) => switch (error) {
  LlmError(:final status?) => const {408, 429, 500, 502, 503, 504, 529}.contains(status),
  LlmError(:final code) => code == LlmError.streamCut,
  DioException(:final type, error: final inner) => switch (type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.connectionError => true,
    DioExceptionType.unknown => inner != null && transientError(inner),
    _ => false,
  },
  SocketException() || HttpException() || TimeoutException() || HandshakeException() => true,
  _ => false,
};

/// 防失控的兜底：碰到了就不再调工具，让模型凭已经查到的作答。
enum AgentLimit {
  /// 用满了 [AgentLoop.maxRounds] 轮还在调工具。
  rounds,

  /// 同一个工具、同样的参数连着 [AgentLoop.repeatLimit] 轮都要调。
  repeated,

  /// 授权关的核对连续或累计没通过的次数到了上限，最后那一步已做成待确认卡片（见
  /// `Authorizer`）。
  checks,
}

/// 这一问结束。
class AgentFinished extends AgentEvent {
  const AgentFinished({this.stopped = false, this.limit, this.output});

  /// 给了 [AgentLoop.output] 时，模型交的、按形状查过的结果。
  final Object? output;

  /// 用户按了停止。
  final bool stopped;

  /// 碰到了兜底：最后那段回答是模型凭已经查到的内容整理的。
  final AgentLimit? limit;
}

/// 结构化输出的档位，从高到低：接口按 JSON Schema 约束、强制调用一个 answer 工具、
/// 只保证是 JSON（json_object）、只靠说明。
enum OutputTier { schema, tool, json, prompt }

/// 这个模型能用哪一档。用的人按「接口地址 + 模型」记。
abstract interface class OutputSupport {
  OutputTier get tier;

  /// 用 [tier] 的请求被服务以参数不对拒绝了：往下降一档。
  void failed(OutputTier tier);
}

/// 这次运行要模型最后交一个符合形状的结果（迷你应用的 ai 给了 output）。结束的办法按
/// [support] 的档位：
/// - schema、json：请求带 response_format，不调工具的那一轮回答就是结果；
/// - tool：多给一个 [answerTool] 工具（参数就是形状），每轮都要求调工具，调到它就结束；
/// - json、prompt：形状写成一条说明放在系统提示后面（整次运行不变，不碍前缀缓存）。
/// 都按 [check] 查，不对就再跑一轮让模型改，还不对抛 [OutputInvalid]。
class RunOutput {
  const RunOutput({required this.schema, required this.describe, required this.check, required this.support});

  /// 形状的 JSON Schema，必须是对象。
  final Map<String, Object?> schema;

  /// 同一个形状的 TypeScript 写法，写进说明。
  final String describe;

  /// 对了返回空，不对返回哪里不对的一句话。
  final String? Function(Object? value) check;
  final OutputSupport support;

  static const answerTool = 'answer';
}

/// 改过一次还是不符合形状。
class OutputInvalid implements Exception {
  const OutputInvalid(this.problem);

  final String problem;

  @override
  String toString() => '模型交的结果不对：$problem';
}

/// 从模型的回答里取出 JSON：去掉代码块围栏和前后的话。取不出为空。
Object? extractJson(String text) {
  var t = text.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(t);
  if (fence != null) t = fence.group(1)!.trim();
  try {
    return jsonDecode(t);
  } on FormatException {
    // 前后有话：从第一个 { 或 [ 起，找能读出来的最长一段。
  }
  final start = t.indexOf(RegExp(r'[\[{]'));
  if (start < 0) return null;
  for (var end = t.length; end > start; end--) {
    final c = t[end - 1];
    if (c != '}' && c != ']') continue;
    try {
      return jsonDecode(t.substring(start, end));
    } on FormatException {
      continue;
    }
  }
  return null;
}

/// 一问一答的循环：模型要调工具就调，把结果作为 `role: tool` 发回去，直到它给出
/// 最终的回复。
///
/// 轮数本身不设低限：难的问题要查很多步，上下文变长有压缩，用户随时能停。只留两
/// 道防失控的兜底（[AgentLimit]）。碰到时不直接报错，而是再发一轮、不许调工具
/// （`tool_choice: none`），让模型把已经查到的整理成回答，并说明还差什么。
///
/// 同一轮里的几个调用并行执行，同一站点的由 [ToolBox] 排队。
///
/// Remi 的对话与写应用的制作会话都跑在它上面，工具那一侧各自实现 [ToolHost]。
class AgentLoop {
  AgentLoop({
    required this.model,
    required this.tools,
    this.maxRounds = 100,
    this.compact,
    this.images,
    this.window,
    this.withReasoning = true,
    this.closingNote,
    this.retryDelay = defaultRetryDelay,
    this.output,
  });

  final ChatModel model;

  /// 给了就要模型最后交一个符合形状的结果，见 [RunOutput]。
  final RunOutput? output;
  final ToolHost tools;

  /// 上下文窗口（只在估出来超过默认窗口的预算时才去取）。给了就在每轮工具结果记下以后
  /// 估一下历史有多长，超过预算（见 [overBudget]）就先压缩再发下一轮，不等服务端以超长
  /// 拒绝：一问里连着调很多轮工具的（写应用）一问就能撑满窗口。不给只在被拒时压。
  final Future<int> Function()? window;

  /// 估长度时推理过程算不算（与 `LlmConfig.echoesReasoning` 一致）。
  final bool withReasoning;

  /// 收尾轮附在请求末尾的那句话，不给用 Remi 的说法（回答用户的问题）。
  final String Function(AgentLimit limit, String reason)? closingNote;

  /// 当前模型能不能看图。历史里的图（工具读到的，见 [ToolOutput.images]）只在发出时按
  /// 它去掉，历史本身不动：存下的字节不变，换回能看图的模型时图还在。为空时一律照发、
  /// 被拒也不重发。
  final ImageSupport? images;

  /// 调工具的轮数上限，到了就收尾。
  final int maxRounds;

  /// 一轮因为网络断了失败，最多重发几次；间隔从 2 秒起翻倍，最长 30 秒（合计约 3 分钟）。
  static const maxRetries = 8;

  static Duration defaultRetryDelay(int attempt) => Duration(seconds: (1 << attempt).clamp(2, 30));

  /// 第几次重发前等多久（测试里换成 0）。
  final Duration Function(int attempt) retryDelay;

  /// 同一个工具用完全相同的参数连着要调这么多轮，这一轮就不执行，直接收尾：结果
  /// 不会变，再调下去只是空转。
  static const repeatLimit = 3;

  /// 一轮请求因为超长被拒时，把历史（不含系统提示）压缩成新的历史，见
  /// `compactHistory`；没有可压的返回空。不给就不重试。
  ///
  /// [overflow] 为真是服务端已经以超长拒绝，必须压；为假是按窗口估出来快满了，压完降不到
  /// 目标的可以不压（返回空）。
  final Future<List<ChatMessage>?> Function(
    List<ChatMessage> history,
    Future<void> cancelled, {
    required bool overflow,
  })?
  compact;

  /// [history] 是到这一问为止的全部消息（含系统提示与刚问的那句）。
  ///
  /// 模型或网络出错时流以那个错误结束；在那之前定下来的轮次已经通过
  /// [AgentCommitted] 交出去了。
  Stream<AgentEvent> run(List<ChatMessage> history, {required Future<void> cancelled}) async* {
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    final working = [...history];
    // 超长时压缩后重发。压缩后又往前走了一轮才允许再压：压完紧接着还是超长，说明
    // 压不下来，照常报错。
    var compacted = false;
    // 碰到兜底以后的收尾轮：给了就是这一轮，只发这一次、不许调工具。
    AgentLimit? limit;
    // 上一轮每个调用（工具名＋参数）连着出现了几轮。
    var streaks = <String, int>{};
    // 这一问里带图的请求被拒过：之后都不发图。
    var withheld = false;
    // 这一轮是去掉图片后的重发：成功了就记下这个模型看不了图。
    var retryingWithoutImages = false;
    // 这一轮因为网络断了重发了几次。
    var retries = 0;
    // 交的结果不对，已经让模型改过一次。
    var repaired = false;
    final output = this.output;
    for (var round = 0; ; round++) {
      final closing = limit != null;
      final tier = output?.support.tier;
      final sendImages = !withheld && (images?.sends ?? true);
      final sent = joinUserRuns(sendImages ? working : [for (final m in working) m.withoutImages()]);
      final shaped = output != null && (tier == OutputTier.json || tier == OutputTier.prompt)
          ? _withShapeNote(sent, output)
          : sent;
      final request = switch (limit) {
        null => shaped,
        final limit => _withNote(shaped, _closingNote(limit)),
      };
      final answering = output != null && tier == OutputTier.tool;
      final specs = [
        ...tools.specs,
        if (answering)
          ToolSpec(
            name: RunOutput.answerTool,
            description: '交出最后的结果。查完、想好以后调用它，参数就是结果。',
            parameters: output.schema,
          ),
      ];
      const forceAnswer = {
        'type': 'function',
        'function': {'name': RunOutput.answerTool},
      };
      final Object? choice = answering
          ? (closing || tools.specs.isEmpty ? forceAnswer : 'required')
          : (closing ? 'none' : null);
      final format = switch (tier) {
        OutputTier.schema => JsonSchemaFormat(output!.schema),
        OutputTier.json => const JsonObjectFormat(),
        _ => null,
      };
      final text = StringBuffer();
      // 推理过程交给界面显示，也留进历史，按服务的要求发回去。
      final reasoning = StringBuffer();
      var thinking = false;
      var received = false;
      TurnEnd? end;
      try {
        await for (final delta in model.stream(
          request,
          specs,
          cancelled: cancelled,
          toolChoice: choice,
          format: format,
        )) {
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
        if (end == null) throw const LlmError('模型服务的回复没有结束就断开了', code: LlmError.streamCut);
      } on ChatCancelled {
        // 停在半句话上：已经显示出来的那半句留在历史里，下一问时模型知道自己说到哪了。
        if (text.isNotEmpty) {
          yield AgentCommitted([ChatMessage.assistant(text.toString(), reasoning: reasoning.toString())]);
        }
        yield const AgentFinished(stopped: true);
        return;
      } on Object catch (error) {
        // 这一档结构化输出服务不认（参数不对）：降一档重发这一轮。
        if (error is LlmError &&
            output != null &&
            tier != OutputTier.prompt &&
            !received &&
            (error.status == 400 || error.status == 422) &&
            !error.contextOverflow) {
          output.support.failed(tier!);
          round--;
          continue;
        }
        // 带图的请求还什么都没收到就被以 400 拒绝：多半是这个模型不收图片。去掉图片重发
        // 这一轮；重发成功才记下它看不了图，重发也失败的照常报那次的错。
        if (error is LlmError &&
            images != null &&
            sendImages &&
            !received &&
            error.status == 400 &&
            !error.contextOverflow &&
            request.any((m) => m.images > 0)) {
          withheld = true;
          retryingWithoutImages = true;
          round--;
          continue;
        }
        // 连接断了：等一会儿重发这一轮（已经显示的这一轮的话由使用方作废）。
        if (transientError(error) && retries < maxRetries && !stopped) {
          retries++;
          final delay = retryDelay(retries);
          yield AgentRetrying(attempt: retries, delay: delay);
          await Future.any([Future<void>.delayed(delay), cancelled]);
          if (stopped) {
            yield const AgentFinished(stopped: true);
            return;
          }
          round--;
          continue;
        }
        if (error is! LlmError) rethrow;
        // 这一轮还什么都没收到就因超长被拒：压缩以后重发这一轮。已经收到了东西（界面
        // 上有了字）的不重发，照常报错。
        final compact = this.compact;
        if (!error.contextOverflow || received || compacted || compact == null) rethrow;
        compacted = true;
        final List<ChatMessage>? shorter;
        try {
          shorter = await compact(working.skip(1).toList(), cancelled, overflow: true);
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
      compacted = false;
      retries = 0;
      if (retryingWithoutImages) {
        retryingWithoutImages = false;
        images!.rejected();
      }

      // 要交结果的：调了 answer，或者没调工具（回答本身就是结果）时查形状。
      if (output != null) {
        final asked = end.toolCalls;
        final answer = asked.where((c) => c.name == RunOutput.answerTool).firstOrNull;
        if (answer != null || asked.isEmpty || closing) {
          final value = answer != null ? _decode(answer.arguments) : extractJson(text.toString());
          final problem = value == null ? '没有找到 JSON' : output.check(value);
          final said = ChatMessage.assistant(
            text.toString(),
            toolCalls: answer == null ? const [] : asked,
            reasoning: reasoning.toString(),
          );
          // 同一轮里别的调用不执行：结果已经交了，或者要先改结果。
          List<ChatMessage> replies(String forAnswer) => [
                if (answer != null)
                  for (final call in asked)
                    ChatMessage.tool(
                      callId: call.id,
                      content: call == answer ? forAnswer : encodeToolResult({'error': '未执行：先交结果'}),
                    ),
              ];
          if (problem == null) {
            yield AgentCommitted([said, ...replies('已收到')], usage: end.usage);
            yield AgentFinished(limit: limit, output: value);
            return;
          }
          if (repaired) throw OutputInvalid(problem);
          repaired = true;
          final fix = '结果不对：$problem。按要求的形状重新交一次。';
          final committed = [
            said,
            ...replies(encodeToolResult({'error': fix})),
            if (answer == null) ChatMessage.user('（应用提示，不是用户说的）$fix只交 JSON。'),
          ];
          working.addAll(committed);
          yield AgentCommitted(committed, usage: end.usage);
          continue;
        }
      }

      // 收尾轮不许调工具；服务端不认 `none` 照样给了调用的，也不执行，说过的话就
      // 是回答。
      final calls = closing ? const <ToolCall>[] : end.toolCalls;
      if (calls.isEmpty) {
        yield AgentCommitted([
          ChatMessage.assistant(text.toString(), reasoning: reasoning.toString()),
        ], usage: end.usage);
        yield AgentFinished(limit: limit);
        return;
      }

      // 单独一个 ask_user：停下来等用户。这条带着调用、还没有结果的回复先记进历史，
      // 用户回答时由对话补上结果（见 AssistantChat.send），之前不会再发请求。参数不
      // 对的照常执行，由工具把错误报回模型。
      if (calls case [final ToolCall ask]) {
        final asked = tools.readAsk(ask);
        if (asked != null) {
          yield AgentCommitted([
            ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString()),
          ], usage: end.usage);
          yield AgentAsked(callId: ask.id, question: asked.question, options: asked.options);
          yield const AgentFinished();
          return;
        }
      }

      // 同一个调用连着要了 [repeatLimit] 轮：这一轮一个都不执行，每个调用编号照样
      // 回一句原因（不然下一次请求会被拒），然后收尾。
      streaks = {
        for (final key in {for (final call in calls) _sameCall(call)}) key: (streaks[key] ?? 0) + 1,
      };
      if (streaks.entries.where((e) => e.value >= repeatLimit).firstOrNull case final repeated?) {
        final name = repeated.key.substring(0, repeated.key.indexOf('\n'));
        final committed = [
          ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString()),
          for (final call in calls)
            ChatMessage.tool(
              callId: call.id,
              content: encodeToolResult({'error': '未执行：已连续 $repeatLimit 次以完全相同的参数调用 $name，结果不会改变。'}),
            ),
        ];
        working.addAll(committed);
        yield const AgentRoundSkipped();
        yield AgentCommitted(committed, usage: end.usage);
        limit = AgentLimit.repeated;
        continue;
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
      final unique = [
        for (final call in calls)
          if (!sameAs.containsKey(call.id)) call,
      ];

      for (final call in unique) {
        yield StepStarted(call, tools.topic(call));
      }
      // 结果与其中又调的工具（run_code 里的）都从这里交出去，后者当作普通的步骤。
      final finished = StreamController<AgentEvent>();
      void inner(ToolCall call, StepTopic topic, ToolRun? run) {
        if (finished.isClosed) return;
        finished.add(run == null ? StepStarted(call, topic) : StepFinished(call.id, run));
      }

      final runs = <String, ToolRun>{};
      final all = Future.wait([
        for (final call in unique)
          tools.run(call, cancelled: cancelled, steps: inner).then((run) {
            runs[call.id] = run;
            if (!finished.isClosed) finished.add(StepFinished(call.id, run));
          }),
      ]);
      unawaited(
        Future.any([all, cancelled]).then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            if (!finished.isClosed) finished.addError(error, stack);
          },
        ).whenComplete(finished.close),
      );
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
      // 工具读到的图附在全部结果后面的一条消息里：结果之间不能插别的消息。
      final shots = [for (final call in unique) ...?runs[call.id]!.output?.images];
      final committed = [
        ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString()),
        for (final call in calls) ChatMessage.tool(callId: call.id, content: runs[sameAs[call.id] ?? call.id]!.content),
        if (shots.isNotEmpty) ChatMessage.attached(imageParts(shots)),
      ];
      working.addAll(committed);
      yield AgentCommitted(committed, usage: end.usage);
      if (runs.values.any((r) => r.ends)) {
        yield const AgentFinished();
        return;
      }
      // 一问里调了很多轮、历史已经超过预算：先压缩再发下一轮。
      final window = this.window;
      final compact = this.compact;
      if (window != null && compact != null && !compacted) {
        final measured = end.usage;
        final tokens = measured != null
            ? measured.total + estimateMessages(committed.skip(1).toList(), withReasoning: withReasoning)
            : estimateRequest(working, tools.specs, withReasoning: withReasoning);
        if (overBudget(tokens, defaultContextWindow) && overBudget(tokens, await window())) {
          final List<ChatMessage>? shorter;
          try {
            shorter = await compact(working.skip(1).toList(), cancelled, overflow: false);
          } on ChatCancelled {
            yield const AgentFinished(stopped: true);
            return;
          }
          if (shorter != null) {
            compacted = true;
            working
              ..removeRange(1, working.length)
              ..addAll(shorter);
            yield AgentCompacted(shorter);
          }
        }
      }
      if (runs.values.any((r) => r.halt)) {
        limit = AgentLimit.checks;
      } else if (round + 1 >= maxRounds) {
        limit = AgentLimit.rounds;
      }
    }
  }

  static Object? _decode(String json) {
    try {
      return jsonDecode(json);
    } on FormatException {
      return null;
    }
  }

  /// 只靠说明（或 json_object）时，形状写成一条系统消息，紧跟在开头的系统提示后面：
  /// 整次运行都在同一个位置、一字不变，前缀缓存照样吃得到。
  static List<ChatMessage> _withShapeNote(List<ChatMessage> messages, RunOutput output) {
    final head = messages.takeWhile((m) => m.role == ChatRole.system).length;
    return [
      ...messages.take(head),
      ChatMessage.system('最后只交一个 JSON（不加说明，不加代码块），形状（TypeScript 写法）：${output.describe}'),
      ...messages.skip(head),
    ];
  }

  /// 收尾轮的请求：末尾补上那句话。末尾已经是一条用户身份的消息（附图的那条）时并进
  /// 它里面：两条用户消息相连，DeepSeek 的推理模型报 400。
  static List<ChatMessage> _withNote(List<ChatMessage> messages, String note) => switch (messages.last) {
    final ChatMessage last when last.attached => [
      ...messages.take(messages.length - 1),
      ChatMessage.attached([...last.parts, TextPart(note)]),
    ],
    _ => [...messages, ChatMessage.user(note)],
  };

  /// 收尾轮附在请求末尾的那句话。只随这一次请求发出，不记进历史。
  String _closingNote(AgentLimit limit) {
    final reason = switch (limit) {
      AgentLimit.rounds => '这一问已经调用了 $maxRounds 轮工具，达到上限',
      AgentLimit.repeated => '同一个工具已连续 $repeatLimit 次以完全相同的参数调用，最后一次未执行',
      AgentLimit.checks => '要办理的操作多次没有通过核对，最后一步已转为待确认卡片，由用户决定',
    };
    if (closingNote case final note?) return note(limit, reason);
    return '（应用提示，不是用户说的）$reason，不能再调用工具。'
        '请根据上面已经查到的内容回答用户的问题，并说明还有哪些没有查到、为什么。';
  }
}

/// 工具读到的图写成附图消息的各段：每张先一句说明（编号、来源，不是用户发的），再是图。
List<ChatPart> imageParts(List<ToolImage> shots) => [
  for (final s in shots) ...[
    TextPart('以下是 App 附上的 ${s.id} 图片${s.piece ?? ''}（来自「${s.source}」），不是用户发的。'),
    ImagePart('data:image/jpeg;base64,${base64Encode(s.jpeg)}'),
  ],
];

/// 认同一个调用的键：工具名加参数。参数能解析就按键排序后重新编码，只是写法不同
/// 的算同一个；解析不了的照原文比。不做规范化（那可能要取数）。
String _sameCall(ToolCall call) {
  Object? canonical(Object? v) => switch (v) {
    final Map<String, Object?> m => {for (final k in m.keys.toList()..sort()) k: canonical(m[k])},
    final List<Object?> l => [for (final e in l) canonical(e)],
    _ => v,
  };
  String args;
  try {
    args = jsonEncode(canonical(jsonDecode(call.arguments)));
  } on FormatException {
    args = call.arguments.trim();
  }
  return '${call.name}\n$args';
}
