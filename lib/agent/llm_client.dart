import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'chat.dart';
import 'sse.dart';

/// 模型服务的连接设置。
class LlmConfig {
  const LlmConfig({required this.baseUrl, required this.apiKey, required this.model});

  /// 形如 `https://api.deepseek.com`、`https://api.openai.com/v1`，末尾带不带斜杠都行。
  final String baseUrl;
  final String apiKey;
  final String model;

  bool get complete => baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty && model.trim().isNotEmpty;

  /// 发回历史时要不要带上每次回复的推理过程（`reasoning_content`）。
  ///
  /// DeepSeek 的思考模式：请求带了工具时，此前每一次回复的推理过程都必须原样传回，
  /// 否则报 400（api-docs.deepseek.com/guides/thinking_mode）。阿里云百炼（通义千问）
  /// 的思考模型从历史回复的 `reasoning_content` 读回推理过程，部分型号默认要求回传
  /// （百炼文档「深度思考·传递思考过程」）。其余服务不认这个字段，带上可能报 400，
  /// 所以只对这两家带。按地址认，不按选的服务商认：「自定义」里填的也可能是它们。
  bool get echoesReasoning {
    final host = Uri.tryParse(baseUrl.trim())?.host ?? '';
    return host == 'api.deepseek.com' || host.endsWith('.aliyuncs.com');
  }

  Uri endpoint(String path) {
    final base = baseUrl.trim();
    return Uri.parse(base.endsWith('/') ? '$base$path' : '$base/$path');
  }
}

/// 对话循环只认这一个口子，测试里换成假的。
abstract interface class ChatModel {
  /// 发一轮对话，流式取回。[cancelled] 完成时中止请求，流随即以 [ChatCancelled] 结束。
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
  });
}

/// 用户按了停止。
class ChatCancelled implements Exception {
  const ChatCancelled();
}

/// OpenAI Chat Completions 格式的客户端。
///
/// **用一个单独的 Dio，不用应用访问学校系统的那个**：那个挂着 Cookie 罐，借用它会
/// 把学校的会话 Cookie 带到模型服务那边去。
class LlmClient implements ChatModel {
  LlmClient(this.config, {Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              // 流式回复两块之间可能停很久（模型在想），按块计不按整次计。
              receiveTimeout: const Duration(seconds: 90),
            ));

  final LlmConfig config;
  final Dio _dio;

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
  }) async* {
    final token = CancelToken();
    unawaited(cancelled.then((_) => token.cancel()));
    final Response<ResponseBody> response;
    try {
      response = await _dio.postUri<ResponseBody>(
        config.endpoint('chat/completions'),
        data: jsonEncode({
          'model': config.model.trim(),
          'messages': [for (final m in messages) m.toJson(withReasoning: config.echoesReasoning)],
          if (tools.isNotEmpty) 'tools': [for (final t in tools) t.toJson()],
          if (tools.isNotEmpty) 'tool_choice': toolChoice ?? 'auto',
          'stream': true,
        }),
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
      throw LlmError(errorMessageOf(await _readAll(body.stream)), status: status);
    }
    try {
      yield* parseChatStream(sseData(body.stream));
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw const ChatCancelled();
      rethrow;
    }
    if (token.isCancelled) throw const ChatCancelled();
  }

  /// 服务端的模型清单，按名字排。
  Future<List<String>> models() async {
    final response = await _dio.getUri<String>(
      config.endpoint('models'),
      options: Options(headers: _headers, responseType: ResponseType.plain, validateStatus: (_) => true),
    );
    final text = response.data ?? '';
    if (response.statusCode != 200) throw LlmError(errorMessageOf(text), status: response.statusCode);
    final json = jsonDecode(text);
    final data = json is Map<String, dynamic> ? json['data'] : null;
    if (data is! List) throw LlmError('模型清单里没有 data 数组');
    return [
      for (final m in data)
        if (m case {'id': final String id}) id,
    ]..sort();
  }

  static Future<String> _readAll(Stream<List<int>> stream) => utf8.decoder.bind(stream).join();
}
