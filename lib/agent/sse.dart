/// 流式回复的解析：字节流 → SSE 事件 → 正文增量与拼好的工具调用。
library;

import 'dart:convert';

import 'chat.dart';

/// 流式回复里的一样东西。
sealed class ChatDelta {
  const ChatDelta();
}

/// 一小段正文。
class TextDelta extends ChatDelta {
  const TextDelta(this.text);

  final String text;
}

/// 一小段推理过程（思考模式的 `reasoning_content`）。
class ReasoningDelta extends ChatDelta {
  const ReasoningDelta(this.text);

  final String text;
}

/// 又有一个工具调用开了头（它的第一块到了），参数还在路上。推理过程在这之前就结束了。
class ToolCallsBegun extends ChatDelta {
  const ToolCallsBegun();
}

/// 一个工具调用的参数又来了一截。[piece] 是新来的这一截。
class ToolCallWriting extends ChatDelta {
  const ToolCallWriting({required this.id, required this.name, required this.piece});

  final String id;
  final String name;
  final String piece;
}

/// 这一次回复结束：拼好的工具调用（可能没有），以及服务端给的结束原因。
class TurnEnd extends ChatDelta {
  const TurnEnd({required this.toolCalls, required this.finishReason, this.usage});

  final List<ToolCall> toolCalls;
  final String? finishReason;

  /// 服务端报的这一次请求的用量；没报为空。
  final TokenUsage? usage;
}

/// 这一次断了，等 [delay] 后重发：之前交出去的作废（见 `ReconnectPlugin`）。模型服务自己不
/// 交它。
class StreamRestarted extends ChatDelta {
  const StreamRestarted({required this.attempt, required this.delay});

  /// 第几次重发，从 1 起。
  final int attempt;
  final Duration delay;
}

/// 一次请求的用量（`usage`）。
class TokenUsage {
  const TokenUsage({
    required this.promptTokens,
    required this.completionTokens,
    this.cachedTokens = 0,
    this.reasoningTokens = 0,
  });

  /// 读一份 `usage`。缓存命中各家写法不同：DeepSeek 是 `prompt_cache_hit_tokens`，OpenAI、百炼是
  /// `prompt_tokens_details.cached_tokens`；都算在 `prompt_tokens` 里面。没报就当没命中。
  static TokenUsage? read(Object? json) {
    if (json case {'prompt_tokens': final int prompt, 'completion_tokens': final int completion}) {
      final cached = switch (json) {
        {'prompt_cache_hit_tokens': final int hit} => hit,
        {'prompt_tokens_details': {'cached_tokens': final int hit}} => hit,
        _ => 0,
      };
      return TokenUsage(
        promptTokens: prompt,
        completionTokens: completion,
        cachedTokens: cached.clamp(0, prompt),
        reasoningTokens: switch (json) {
          {'completion_tokens_details': {'reasoning_tokens': final int n}} => n,
          _ => 0,
        },
      );
    }
    return null;
  }

  /// 发过去的全部内容（系统提示、工具定义、历史）。
  final int promptTokens;

  /// [promptTokens] 里命中缓存的。
  final int cachedTokens;

  /// 这一次回复，含推理过程。
  final int completionTokens;

  /// [completionTokens] 里推理过程的。
  final int reasoningTokens;

  /// 发过去的加上这一次回复：下一次请求里，到这条回复为止的前缀大约这么长。
  int get total => promptTokens + completionTokens;
}

/// 模型服务在流里报的错（`{"error": {...}}`），或者 HTTP 层的错。
class LlmError implements Exception {
  const LlmError(this.message, {this.status, this.code});

  /// 服务端的原话。
  final String message;
  final int? status;

  /// 服务端给的错误代码（`error.code`），没给为空。
  final String? code;

  /// 我们自己用的代码：流式回复没收到结尾就断了。
  static const streamCut = 'stream_cut';

  /// 发过去的内容超出了模型的上下文长度。各家的说法（2026-11-30 核对）：
  /// - OpenAI：`code` 为 `context_length_exceeded`，原话「This model's maximum context
  ///   length is N tokens…」；
  /// - DeepSeek：原话同 OpenAI 的「maximum context length」；
  /// - 阿里云百炼：`InvalidParameter`，原话「Range of input length should be [1, N]」。
  bool get contextOverflow =>
      code == 'context_length_exceeded' ||
      message.contains('context_length_exceeded') ||
      message.contains('maximum context length') ||
      message.contains('Range of input length should be');

  /// 账户余额不足、欠费：DeepSeek 用 402，OpenAI 与阿里云百炼写在代码里。
  bool get unpaid => status == 402 || code == 'insufficient_quota' || code == 'Arrearage';

  /// Key 无效、余额不足、没有权限：用户处理以前，再试也一样。
  bool get refused => unpaid || status == 401 || status == 403;

  @override
  String toString() => status == null ? message : 'HTTP $status：$message';
}

/// 从字节流里切出 SSE 的 `data` 负载，一个事件一条。
///
/// **先整体按 UTF-8 解码再按行切**，不逐块解码：网络分块不认字符边界，一个汉字的
/// 三个字节常被切在两块里，逐块解码就成了乱码。一个事件的多行 `data` 按规范用换
/// 行拼起来；注释行（冒号开头，常用作保活）与 `event:`、`id:` 这些字段不要。
Stream<String> sseData(Stream<List<int>> bytes) async* {
  // 用 bind 而不是 transform：Dio 给的是 Stream<Uint8List>，在它上面 transform 一个
  // 收 List<int> 的转换器，运行时类型检查过不去。
  final lines = const LineSplitter().bind(utf8.decoder.bind(bytes));
  final data = <String>[];
  await for (final line in lines) {
    if (line.isEmpty) {
      if (data.isNotEmpty) {
        yield data.join('\n');
        data.clear();
      }
      continue;
    }
    if (line.startsWith(':')) continue;
    if (!line.startsWith('data:')) continue;
    var value = line.substring(5);
    if (value.startsWith(' ')) value = value.substring(1);
    data.add(value);
  }
  // 流在最后一个空行之前就断了：已经收齐的那条照样算。
  if (data.isNotEmpty) yield data.join('\n');
}

/// 把 Chat Completions 的流式块拼成 [ChatDelta]。
///
/// 工具调用是一块一块来的：同一个调用的标识与名字只在第一块出现，参数分成很多段
/// 陆续到达。**按 `index` 归拢**，不按标识——后面那些块根本不带标识。
///
/// 结尾的 `[DONE]`、没有 `choices` 的块（有的服务最后单独发一块用量统计）、
/// `content` 为 null 的块都是正常的，跳过。流在没有任何结束标记时断开也算结束：
/// 有的兼容服务不发 `[DONE]`。
Stream<ChatDelta> parseChatStream(Stream<String> events) async* {
  final calls = <int, _PartialCall>{};
  String? finish;
  TokenUsage? usage;
  await for (final event in events) {
    final text = event.trim();
    if (text.isEmpty) continue;
    if (text == '[DONE]') break;
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw LlmError('模型服务返回了无法解析的内容：${_clip(text)}');
    }
    if (json is! Map<String, dynamic>) {
      throw LlmError('模型服务返回的不是对象：${_clip(text)}');
    }
    if (json['error'] case final Object error) throw LlmError(_errorText(error), code: _errorCode(error));
    // 用量在最后单独一块，那一块的 choices 是空的，要先读。没要也照样读：DeepSeek
    // 不论要不要都在最后一块给。
    usage = TokenUsage.read(json['usage']) ?? usage;
    final choices = json['choices'];
    if (choices is! List || choices.isEmpty) continue;
    final choice = choices.first;
    if (choice is! Map<String, dynamic>) continue;
    if (choice['finish_reason'] case final String reason) finish = reason;
    final delta = choice['delta'];
    if (delta is! Map<String, dynamic>) continue;
    // DeepSeek、百炼用 reasoning_content；另有一些兼容服务（OpenRouter、vLLM 等）用
    // reasoning。同一块里两个都有时只认前者，不重复算。
    final reasoning = delta['reasoning_content'] ?? delta['reasoning'];
    if (reasoning case final String piece when piece.isNotEmpty) yield ReasoningDelta(piece);
    if (delta['content'] case final String content when content.isNotEmpty) {
      yield TextDelta(content);
    }
    final toolCalls = delta['tool_calls'];
    var started = false;
    final written = <_PartialCall>{};
    if (toolCalls is List) {
      for (final raw in toolCalls) {
        if (raw is! Map<String, dynamic>) continue;
        final index = raw['index'];
        if (index is! int) {
          throw LlmError('模型服务返回的工具调用缺少 index：${_clip(jsonEncode(raw))}');
        }
        final call = calls.putIfAbsent(index, () {
          started = true;
          return _PartialCall();
        });
        if (raw['id'] case final String id when id.isNotEmpty) call.id = id;
        if (raw['function'] case final Map<String, dynamic> fn) {
          if (fn['name'] case final String name when name.isNotEmpty) call.name = name;
          if (fn['arguments'] case final String args when args.isNotEmpty) {
            call.arguments.write(args);
            call.fresh.write(args);
            written.add(call);
          }
        }
      }
    }
    if (started) yield const ToolCallsBegun();
    for (final call in written) {
      if ((call.id, call.name) case (final id?, final name?)) {
        yield ToolCallWriting(id: id, name: name, piece: '${call.fresh}');
        call.fresh.clear();
      }
    }
  }
  final indices = calls.keys.toList()..sort();
  yield TurnEnd(
    toolCalls: [
      for (final i in indices) calls[i]!.build(i),
    ],
    finishReason: finish,
    usage: usage,
  );
}

class _PartialCall {
  String? id;
  String? name;
  final arguments = StringBuffer();

  /// [arguments] 里还没交出去的。
  final fresh = StringBuffer();

  ToolCall build(int index) {
    final id = this.id, name = this.name;
    if (id == null || name == null) {
      throw LlmError('模型服务返回的第 $index 个工具调用缺少${id == null ? '标识' : '名称'}');
    }
    final args = arguments.toString();
    // 不带参数的调用有的服务给空串，规范上应是一个空对象。
    return ToolCall(id: id, name: name, arguments: args.trim().isEmpty ? '{}' : args);
  }
}

/// 服务端错误对象里给人看的那句话。各家都照 OpenAI 放在 `message` 里。
String _errorText(Object error) => switch (error) {
      {'message': final String message} => message,
      final String message => message,
      _ => jsonEncode(error),
    };

/// 服务端错误对象里的错误代码。
String? _errorCode(Object error) => switch (error) {
      {'code': final String code} => code,
      _ => null,
    };

/// 从非 200 的响应体里取出服务端的错误代码；没有为空。
String? errorCodeOf(String body) {
  try {
    if (jsonDecode(body) case {'error': final Object error}) return _errorCode(error);
    if (jsonDecode(body) case {'code': final String code}) return code;
  } on FormatException {
    // 不是 JSON，没有代码。
  }
  return null;
}

/// 从非 200 的响应体里取出服务端的原话；不是 JSON 就原样截一段。
String errorMessageOf(String body) {
  try {
    final json = jsonDecode(body);
    if (json case {'error': final Object error}) return _errorText(error);
    if (json case {'message': final String message}) return message;
  } on FormatException {
    // 不是 JSON（网关的 HTML 错误页之类），下面原样给出。
  }
  return _clip(body);
}

String _clip(String text) => text.length <= 300 ? text : '${text.substring(0, 300)}…';
