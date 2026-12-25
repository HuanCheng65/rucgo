import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../plugins/kernel.dart' show Plugin;
import 'agent_run.dart';
import 'chat.dart';
import 'llm_client.dart';
import 'loop_plugins.dart';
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

/// 模型正在写一条给用户的消息（`tell_user`）。[arguments] 是到现在为止写出来的参数。写完以后是一次
/// 普通的调用，有它自己的 [StepStarted]。
class AgentSaying extends AgentEvent {
  const AgentSaying({required this.callId, required this.tool, required this.arguments});

  final String callId;
  final String tool;
  final String arguments;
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
  /// `AuthSession`）。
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

/// 不在任何对话里的一次运行（迷你应用问模型、评测）：循环的各个服务用 App 自带的那几份
/// （见 `loop_plugins.dart`），不经过用户装的插件。Remi 的对话、自动任务与写应用走
/// `AgentSession`。
///
/// 轮数本身不设低限：难的问题要查很多步，上下文变长有压缩，用户随时能停。只留几道防失控的
/// 兜底（[AgentLimit]）。碰到时不直接报错，而是再发一轮、不许调工具（`tool_choice: none`），
/// 让模型把已经查到的整理成回答，并说明还差什么。
class AgentLoop {
  AgentLoop({
    required this.model,
    required this.tools,
    this.maxRounds = 100,
    this.images,
    this.closingNote,
    this.retryDelay = defaultRetryDelay,
    this.output,
    this.plugins = const [],
  });

  final ChatModel model;
  final ToolHost tools;

  /// 同 [AgentRun.maxRounds]。
  final int maxRounds;

  /// 同 [AgentRun.images]。
  final ImageSupport? images;

  /// 同 [AgentRun.closingNote]。
  final String Function(AgentLimit limit, String reason)? closingNote;

  /// 第几次重发前等多久（测试里换成 0）。
  final Duration Function(int attempt) retryDelay;

  /// 同 [AgentRun.output]。
  final RunOutput? output;

  /// 接着自带的那些再装的。
  final List<Plugin> plugins;

  /// 一轮因为网络断了失败，最多重发几次；间隔从 2 秒起翻倍，最长 30 秒（合计约 3 分钟）。
  static const maxRetries = 8;

  static Duration defaultRetryDelay(int attempt) => Duration(seconds: (1 << attempt).clamp(2, 30));

  /// 同一个工具用完全相同的参数连着要调这么多轮，这一轮就不执行，直接收尾：结果
  /// 不会变，再调下去只是空转。
  static const repeatLimit = 3;

  /// [history] 是到这一问为止的全部消息（开头是系统提示时一并给）。
  ///
  /// 模型或网络出错时流以那个错误结束；在那之前定下来的轮次已经通过
  /// [AgentCommitted] 交出去了。
  Stream<AgentEvent> run(List<ChatMessage> history, {required Future<void> cancelled}) {
    final kernel = loopKernel([...agentLoopPlugins(retryDelay: retryDelay), ...plugins]);
    final system = history.firstOrNull?.role == ChatRole.system ? history.first : null;
    return kernel.stream(
      agentDriver,
      AgentRun(
        kernel: kernel,
        model: model,
        tools: tools,
        system: system,
        history: system == null ? history : history.sublist(1),
        cancelled: cancelled,
        images: images,
        output: output,
        maxRounds: maxRounds,
        closingNote: closingNote,
      ),
    );
  }
}

/// 工具读到的图写成附图消息的各段：每张先一句说明（编号、来源，不是用户发的），再是图。
List<ChatPart> imageParts(List<ToolImage> shots) => [
  for (final s in shots) ...[
    TextPart(s.source == null
        ? '以下是 ${s.id} ${s.piece ?? ''}的图片。'
        : '以下是 App 附上的 ${s.id} 图片${s.piece ?? ''}（来自「${s.source}」），不是用户发的。'),
    ImagePart('data:image/jpeg;base64,${base64Encode(s.jpeg)}'),
  ],
];
