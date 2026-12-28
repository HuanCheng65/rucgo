import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../net/traffic.dart';
import '../net/zipped_requests.dart';
import 'chat.dart';
import 'context_budget.dart' show estimateMessages, estimateTokens;
import 'intent_check.dart';
import 'model_usage.dart';
import 'sse.dart';

/// 让模型想多少。[auto] 不传任何参数，由服务按模型的默认来。
enum ThinkingEffort { auto, low, medium, high }

/// 模型服务的连接设置。
class LlmConfig {
  const LlmConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.thinking = ThinkingEffort.auto,
    this.provider,
    this.use = const ModelUse(ModelUseKind.other),
  });

  /// 形如 `https://api.deepseek.com`、`https://api.openai.com/v1`，末尾带不带斜杠都行。
  final String baseUrl;
  final String apiKey;
  final String model;
  final ThinkingEffort thinking;

  /// 选的服务商（`LlmProvider.id`），决定用哪种接口格式。为空按 OpenAI 的。
  final String? provider;

  /// 做什么用，记进用量（见 `model_usage.dart`）。
  final ModelUse use;

  LlmConfig forUse(ModelUseKind kind, [String? id]) => LlmConfig(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        thinking: thinking,
        provider: provider,
        use: ModelUse(kind, id),
      );

  /// 同一个服务，换一个模型，思考强度回到自动。
  LlmConfig withModel(String model) =>
      LlmConfig(baseUrl: baseUrl, apiKey: apiKey, model: model, provider: provider, use: use);

  bool get complete => baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty && model.trim().isNotEmpty;

  /// 发回历史时要不要带上每次回复的推理过程（`reasoning_content`）。
  ///
  /// DeepSeek 的思考模式：请求带了工具时，此前每一次回复的推理过程都必须原样传回，
  /// 否则报 400（api-docs.deepseek.com/guides/thinking_mode）。阿里云百炼（通义千问）
  /// 的思考模型从历史回复的 `reasoning_content` 读回推理过程，部分型号默认要求回传
  /// （百炼文档「深度思考·传递思考过程」）。其余服务不认这个字段，带上可能报 400，
  /// 所以只对这两家带。按地址认，不按选的服务商认：「自定义」里填的也可能是它们。
  bool get echoesReasoning {
    final host = _host;
    return host == 'api.deepseek.com' || host.endsWith('.aliyuncs.com');
  }

  String get _host => Uri.tryParse(baseUrl.trim())?.host ?? '';

  /// 流式请求要不要带 `stream_options: {include_usage: true}`，让服务端在最后一块报
  /// 用量。OpenAI（developers.openai.com 的 Chat Completions 参考）、DeepSeek
  /// （api-docs.deepseek.com/api/create-chat-completion）、阿里云百炼（help.aliyun.com
  /// 的「流式输出」）的文档都写了这个参数。其余服务认不认不知道，带了不认的参数
  /// 可能报 400，就不带，用量改按字数估（见 `context_budget.dart`）。
  bool get reportsUsage {
    final host = _host;
    return host == 'api.openai.com' || host == 'api.deepseek.com' || host.endsWith('.aliyuncs.com');
  }

  /// 按 [thinking] 加进请求体的参数。各家写法不同，以 2026-11-30 的官方文档为准；认不
  /// 出是哪家、或者文档里这个模型不支持思考，就什么都不加：传了不认的参数，有的服务
  /// 直接报 400，这一问就答不成了。
  ///
  /// - DeepSeek（api-docs.deepseek.com/api/create-chat-completion、guides/thinking_mode）：
  ///   顶层 `thinking: {type: enabled}` 开关，`reasoning_effort` 只有 low、high、max
  ///   三档真有区别（medium 只是兼容写法，等同 high），所以低、中、高给 low、high、max。
  ///   现行的 deepseek-flash、deepseek-v4-pro 都支持。
  /// - 阿里云百炼（help.aliyun.com/zh/model-studio/deep-thinking）：顶层 `enable_thinking`
  ///   与 `thinking_budget`（思考最多用多少 token）。只给文档列为混合思考或仅思考的型号；
  ///   预算取 4096、16384、32768，低于文档里最小的上限（qwen-plus 81920，另见报错原话
  ///   里的 38912）。qwen4-max、qwen3.8 系列同时给 reasoning_effort 会报错，所以只给预算。
  /// - 其余（OpenAI 及兼容端，developers.openai.com/api/reference/resources/chat）：
  ///   `reasoning_effort` 的 low、medium、high，只给 GPT-5、GPT-6 与 o 系列这些推理模型。
  Map<String, Object?> get thinkingParams {
    if (thinking == ThinkingEffort.auto) return const {};
    final host = _host;
    final name = model.trim().toLowerCase();
    if (host == 'api.deepseek.com') {
      if (!name.startsWith('deepseek-')) return const {};
      return {
        'thinking': {'type': 'enabled'},
        'reasoning_effort': switch (thinking) {
          ThinkingEffort.low => 'low',
          ThinkingEffort.medium => 'high',
          ThinkingEffort.high || ThinkingEffort.auto => 'max',
        },
      };
    }
    if (host.endsWith('.aliyuncs.com')) {
      if (!_bailianThinking.hasMatch(name)) return const {};
      return {
        'enable_thinking': true,
        'thinking_budget': switch (thinking) {
          ThinkingEffort.low => 4096,
          ThinkingEffort.medium => 16384,
          ThinkingEffort.high || ThinkingEffort.auto => 32768,
        },
      };
    }
    if (!_openaiReasoning.hasMatch(name)) return const {};
    return {
      'reasoning_effort': switch (thinking) {
        ThinkingEffort.low => 'low',
        ThinkingEffort.medium => 'medium',
        ThinkingEffort.high || ThinkingEffort.auto => 'high',
      },
    };
  }

  /// 核对请求（见 `intent_check.dart`）加进请求体的参数：关掉思考、温度 0、限制答复长度。
  /// 各家写法以 2026-12-01 的官方文档为准：
  ///
  /// - DeepSeek（api-docs.deepseek.com/api/create-chat-completion、guides/thinking_mode）：
  ///   不传时思考默认开着；`thinking: {type: disabled}` 关掉。长度用 `max_tokens`，
  ///   `temperature` 在非思考模式下生效。
  /// - 阿里云百炼（help.aliyun.com/zh/model-studio/deep-thinking）：混合思考的型号用
  ///   `enable_thinking: false` 关掉（qwen-plus、qwen-flash 本就默认不开，新一代 qwen3.6、
  ///   3.7 系列默认开）。只思考的型号关不掉，不传。
  /// - OpenAI（developers.openai.com/api/reference/resources/chat）：长度用
  ///   `max_completion_tokens`（`max_tokens` 已弃用、o 系列不收）。推理模型的
  ///   `reasoning_effort` 能取哪几档随型号而定，文档没写 gpt-5.4-mini 收不收 none、minimal，
  ///   就不传，按模型默认想；推理的 token 也算在这个上限里，所以推理模型的上限放宽到
  ///   [reasoningHeadroom]，温度也不传。
  /// - 其余兼容服务：`max_tokens` 与 `temperature: 0`，OpenAI 格式的通用参数。
  Map<String, Object?> checkParams(int maxTokens) {
    final host = _host;
    final name = model.trim().toLowerCase();
    if (host == 'api.deepseek.com') {
      return {
        if (name.startsWith('deepseek-')) 'thinking': {'type': 'disabled'},
        'max_tokens': maxTokens,
        'temperature': 0,
      };
    }
    if (host.endsWith('.aliyuncs.com')) {
      return {
        if (_bailianThinking.hasMatch(name)) 'enable_thinking': false,
        'max_tokens': maxTokens,
        'temperature': 0,
      };
    }
    if (host == 'api.openai.com') {
      if (_openaiReasoning.hasMatch(name)) return {'max_completion_tokens': maxTokens + reasoningHeadroom};
      return {'max_completion_tokens': maxTokens, 'temperature': 0};
    }
    return {'max_tokens': maxTokens, 'temperature': 0};
  }

  /// 推理模型核对时多给的长度：它先想再答，想的部分也算在上限里。
  static const reasoningHeadroom = 4096;

  /// 百炼「深度思考」文档里能开关思考的型号：qwen-plus、qwen-flash，qwen3.5 起的各代、
  /// qwen4，百炼上的 deepseek-v4 系列与 glm-5 系列。
  static final _bailianThinking = RegExp(r'^(qwen-plus|qwen-flash|qwen3\.[5-9]|qwen4|deepseek-v4|glm-5)');

  /// OpenAI 的推理模型：gpt-5、gpt-6 各型号与 o1、o3、o4 这些。
  static final _openaiReasoning = RegExp(r'^(gpt-[56]|o\d)');

  Uri endpoint(String path) {
    final base = baseUrl.trim();
    return Uri.parse(base.endsWith('/') ? '$base$path' : '$base/$path');
  }
}

/// 把人贴来的接口地址理成 [LlmConfig.baseUrl] 要的样子：没写协议的补上 https://，从文档里
/// 连着具体接口一起复制来的，去掉末尾那一段。
String tidyBaseUrl(String text) {
  final url = text.trim().replaceFirst(RegExp(r'/+(chat/completions|audio/transcriptions)/*$'), '');
  return url.isEmpty || url.contains('://') ? url : 'https://$url';
}

/// 对话循环只认这一个口子，测试里换成假的。
abstract interface class ChatModel {
  /// 发一轮对话，流式取回。[cancelled] 完成时中止请求，流随即以 [ChatCancelled] 结束。
  /// [toolChoice] 原样作为 `tool_choice` 发出，不给按 `auto`；只在有 [tools] 时发。
  /// [format] 给了就要模型的回答本身是 JSON。
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  });
}

/// 连着一家模型服务的客户端：对话、核对、模型清单都从它走。接口格式不同的服务商各给自己的一种。
abstract interface class ModelConnection implements ChatModel, CheckModel {
  /// 服务端的模型清单。
  Future<List<String>> models();

  /// 这个模型的上下文窗口，清单里没写为空。
  Future<int?> contextWindow();
}

/// 用户按了停止。
class ChatCancelled implements Exception {
  const ChatCancelled();
}

/// OpenAI Chat Completions 格式的客户端。
///
/// **用一个单独的 Dio，不用应用访问学校系统的那个**：那个挂着 Cookie 罐，借用它会
/// 把学校的会话 Cookie 带到模型服务那边去。
class LlmClient implements ModelConnection {
  LlmClient(this.config, {Dio? dio, this.meter})
      : _dio = dio ??
            (Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              // 流式回复两块之间可能停很久（模型在想），按块计不按整次计。
              receiveTimeout: const Duration(seconds: 90),
            ))..httpClientAdapter = ZippedRequests(MeteredAdapter(TrafficUse.model)));

  final LlmConfig config;
  final Dio _dio;

  /// 每次请求结束时记一笔用量。
  final void Function(UsageRecord record)? meter;

  /// 上一次请求发过去多长：下一次没拿到用量时，前面这么长按命中缓存估。
  var _lastPrompt = 0;

  /// 跑一次请求，边转交边记账。服务报了用量就用它的；没报（不支持、断了、用户停下）按字数估。
  Stream<ChatDelta> _metered(List<ChatMessage> messages, Object? tools, Stream<ChatDelta> Function() run) async* {
    final meter = this.meter;
    if (meter == null) {
      yield* run();
      return;
    }
    final began = DateTime.now();
    final wrote = StringBuffer();
    var thought = 0;
    TokenUsage? usage;
    var answered = false;
    try {
      await for (final delta in run()) {
        answered = true;
        switch (delta) {
          case TextDelta(:final text):
            wrote.write(text);
          case ReasoningDelta(:final text):
            thought += text.length;
            wrote.write(text);
          case TurnEnd():
            usage = delta.usage;
            for (final call in delta.toolCalls) {
              wrote.write(call.arguments);
            }
          case ToolCallsBegun() || ToolCallWriting() || StreamRestarted():
            break;
        }
        yield delta;
      }
    } finally {
      // 一个字都没回来的（连不上、被拒）不收钱。
      if (answered) {
        final known = usage;
        final TokenUsage counted;
        if (known == null) {
          final prompt = estimateMessages(messages, withReasoning: config.echoesReasoning) +
              (tools == null ? 0 : estimateTokens(jsonEncode(tools)));
          counted = TokenUsage(
            promptTokens: prompt,
            completionTokens: estimateTokens(wrote.toString()),
            cachedTokens: _lastPrompt < prompt ? _lastPrompt : prompt,
            reasoningTokens: thought,
          );
        } else {
          counted = known;
        }
        _lastPrompt = counted.promptTokens;
        meter(UsageRecord.tokens(
          counted,
          at: began,
          use: config.use,
          host: config._host,
          model: config.model.trim(),
          estimated: known == null,
        ));
      }
    }
  }

  Map<String, String> get _headers => {
        'Authorization': 'Bearer ${config.apiKey.trim()}',
        'Content-Type': 'application/json',
      };

  @override
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  }) =>
      _metered(messages, tools.isEmpty ? null : [for (final t in tools) t.toJson()], () => _stream({
        'model': config.model.trim(),
        'messages': [for (final m in messages) m.toJson(withReasoning: config.echoesReasoning)],
        if (tools.isNotEmpty) 'tools': [for (final t in tools) t.toJson()],
        if (tools.isNotEmpty) 'tool_choice': toolChoice ?? 'auto',
        'stream': true,
        if (config.reportsUsage) 'stream_options': {'include_usage': true},
        if (format != null) 'response_format': format.toJson(),
        ...config.thinkingParams,
      }, cancelled));

  Stream<ChatDelta> _stream(Map<String, Object?> request, Future<void> cancelled) async* {
    final token = CancelToken();
    unawaited(cancelled.then((_) => token.cancel()));
    final Response<ResponseBody> response;
    try {
      response = await _dio.postUri<ResponseBody>(
        config.endpoint('chat/completions'),
        data: jsonEncode(request),
        options: Options(
          headers: {..._headers, 'Accept': 'text/event-stream'},
          responseType: ResponseType.stream,
          // 非 200 也要读出响应体：服务端的原话（Key 无效、模型不存在、余额不足）
          // 就在里面，只报一个状态码等于什么都没说。
          validateStatus: (_) => true,
        ),
        cancelToken: token,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw const ChatCancelled();
      rethrow;
    }
    final body = response.data!;
    final status = response.statusCode ?? 0;
    if (status != 200) {
      final text = await _readAll(body.stream);
      throw LlmError(errorMessageOf(text), status: status, code: errorCodeOf(text));
    }
    try {
      // 不用 yield*：它把错误直接转出去，下面接不住，停下时外面收到的就成了断线。
      await for (final delta in parseChatStream(sseData(body.stream))) {
        yield delta;
      }
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw const ChatCancelled();
      rethrow;
    }
    if (token.isCancelled) throw const ChatCancelled();
  }

  /// 核对请求：不带工具，按 [LlmConfig.checkParams] 关掉思考、限制长度，流式取回后
  /// 拼成一段文字。用流式是与对话走同一条路：有的服务（百炼的部分型号）只收流式。
  @override
  Future<String> answer(List<ChatMessage> messages, {required int maxTokens}) async {
    final response = await _dio.postUri<ResponseBody>(
      config.endpoint('chat/completions'),
      data: jsonEncode({
        'model': config.model.trim(),
        'messages': [for (final m in messages) m.toJson()],
        'stream': true,
        if (config.reportsUsage) 'stream_options': {'include_usage': true},
        ...config.checkParams(maxTokens),
      }),
      options: Options(
        headers: {..._headers, 'Accept': 'text/event-stream'},
        responseType: ResponseType.stream,
        validateStatus: (_) => true,
      ),
    );
    final body = response.data!;
    final status = response.statusCode ?? 0;
    if (status != 200) {
      final text = await _readAll(body.stream);
      throw LlmError(errorMessageOf(text), status: status, code: errorCodeOf(text));
    }
    final text = StringBuffer();
    var ended = false;
    await for (final delta in _metered(messages, null, () => parseChatStream(sseData(body.stream)))) {
      switch (delta) {
        case TextDelta(text: final piece):
          text.write(piece);
        case TurnEnd():
          ended = true;
        case ReasoningDelta() || ToolCallsBegun() || ToolCallWriting() || StreamRestarted():
          break;
      }
    }
    if (!ended) throw const LlmError('模型服务的回复没有结束就断开了');
    return text.toString();
  }

  /// 服务端的模型清单，按名字排。
  @override
  Future<List<String>> models() async => [
        for (final m in await _modelEntries())
          if (m case {'id': final String id}) id,
      ]..sort();

  /// 设置里这个模型的上下文窗口（token 数），取自模型清单里它那一项；清单里没写为
  /// 空。认一些兼容服务的写法：OpenRouter 的 `context_length`、Groq 的
  /// `context_window`、vLLM 的 `max_model_len`。预设的几个模型不靠这个，见
  /// `presetWindows`。
  @override
  Future<int?> contextWindow() async {
    final name = config.model.trim();
    for (final m in await _modelEntries()) {
      if (m case {'id': final String id} when id == name) {
        for (final key in const ['context_length', 'context_window', 'max_model_len']) {
          if (m[key] case final int window when window > 0) return window;
        }
        return null;
      }
    }
    return null;
  }

  Future<List<Object?>> _modelEntries() async {
    final response = await _dio.getUri<String>(
      config.endpoint('models'),
      options: Options(headers: _headers, responseType: ResponseType.plain, validateStatus: (_) => true),
    );
    final text = response.data ?? '';
    if (response.statusCode != 200) {
      throw LlmError(errorMessageOf(text), status: response.statusCode, code: errorCodeOf(text));
    }
    final json = jsonDecode(text);
    final data = json is Map<String, dynamic> ? json['data'] : null;
    if (data is! List) throw LlmError('模型清单里没有 data 数组');
    return data;
  }

  /// 读取非 200 错误响应体，限制最多 64 KiB，防止异常网关返回超大页面撑爆内存。
  static Future<String> _readAll(Stream<List<int>> stream) async {
    const limit = 64 * 1024;
    final bytes = <int>[];
    await for (final chunk in stream) {
      final remaining = limit - bytes.length;
      if (remaining <= 0) break;
      if (chunk.length <= remaining) {
        bytes.addAll(chunk);
      } else {
        bytes.addAll(chunk.sublist(0, remaining));
        break;
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
