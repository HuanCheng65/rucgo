import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../agent/sse.dart' show LlmError, errorCodeOf, errorMessageOf;

/// 识别服务的三种接口写法。以 2026-11 的官方文档为准。
enum SpeechApi {
  /// OpenAI 的 `POST {base}/audio/transcriptions`：multipart 的 `file` 与 `model`，回
  /// `{"text": …}`。自定义的服务也按这一种。
  openai,

  /// DeepSeek 的 `POST https://api.deepseek.com/v1/tools/asr`：multipart 只有 `file`，没
  /// 有模型与语言可选；只收 16 位 PCM 的 WAV 或 Ogg Opus，至多 8 MiB、120 秒；回
  /// `{"request_id", "text", "duration_ms"}`。
  deepseek,

  /// 阿里云百炼的 qwen3-asr 系列走兼容模式的 `POST {base}/chat/completions`：用户消息
  /// 里放一段 `input_audio`（base64 的 data URL），结果在 `choices[0].message.content`；
  /// 至多 5 分钟、base64 至多 10 MB。
  qwen,
}

/// 识别服务的连接设置。
class SpeechConfig {
  const SpeechConfig({required this.baseUrl, required this.apiKey, required this.model});

  /// 与对话的接口地址同一种写法，末尾带不带斜杠都行。
  final String baseUrl;
  final String apiKey;

  /// 识别模型。DeepSeek 没有模型可选，为空。
  final String model;

  /// 按地址认是哪一种接口，不按选的服务商认：「自定义」与「与对话相同」里填的也可能
  /// 是这两家。与 `LlmConfig.echoesReasoning` 同一种认法。
  SpeechApi get api {
    final host = Uri.tryParse(baseUrl.trim())?.host ?? '';
    if (host == 'api.deepseek.com') return SpeechApi.deepseek;
    if (host.endsWith('.aliyuncs.com')) return SpeechApi.qwen;
    return SpeechApi.openai;
  }

  bool get complete =>
      baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty && (api == SpeechApi.deepseek || model.trim().isNotEmpty);

  /// 发到哪里。
  ///
  /// DeepSeek 对话的地址不带 `/v1`（`https://api.deepseek.com`），识别却在 `/v1/tools/asr`；
  /// 填的地址带不带 `/v1` 都落到同一处。
  Uri get endpoint {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return switch (api) {
      SpeechApi.openai => Uri.parse('$base/audio/transcriptions'),
      SpeechApi.qwen => Uri.parse('$base/chat/completions'),
      SpeechApi.deepseek => Uri.parse('${base.endsWith('/v1') ? base : '$base/v1'}/tools/asr'),
    };
  }
}

/// 一次识别请求：发到哪、带什么头、请求体（multipart 或 JSON 字符串）。拆出来是为了
/// 单测里核对三家的组装。
class SpeechRequest {
  const SpeechRequest(this.uri, this.headers, this.body);

  final Uri uri;
  final Map<String, String> headers;

  /// [FormData]，或者 JSON 字符串。
  final Object body;
}

/// 按 [config] 组装识别 [wav] 的请求。
SpeechRequest buildSpeechRequest(SpeechConfig config, Uint8List wav) {
  final auth = {'Authorization': 'Bearer ${config.apiKey.trim()}'};
  MultipartFile file() => MultipartFile.fromBytes(wav, filename: 'speech.wav', contentType: DioMediaType('audio', 'wav'));
  return switch (config.api) {
    SpeechApi.openai => SpeechRequest(
        config.endpoint,
        auth,
        FormData.fromMap({'file': file(), 'model': config.model.trim()}),
      ),
    SpeechApi.deepseek => SpeechRequest(config.endpoint, auth, FormData.fromMap({'file': file()})),
    SpeechApi.qwen => SpeechRequest(
        config.endpoint,
        {...auth, 'Content-Type': 'application/json'},
        jsonEncode({
          'model': config.model.trim(),
          'messages': [
            {
              'role': 'user',
              'content': [
                {
                  'type': 'input_audio',
                  'input_audio': {'data': 'data:audio/wav;base64,${base64Encode(wav)}'},
                },
              ],
            },
          ],
          'stream': false,
        }),
      ),
  };
}

/// 从 200 的响应体里取出识别出的文字。认不出的格式照原样报出来，不当成没听清。
String parseTranscript(SpeechApi api, String body) {
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    throw LlmError('识别服务返回了无法解析的内容：${_clip(body)}');
  }
  final text = switch ((api, json)) {
    (SpeechApi.openai || SpeechApi.deepseek, {'text': final String text}) => text,
    (SpeechApi.qwen, {'choices': [{'message': {'content': final String text}}, ...]}) => text,
    _ => throw LlmError('识别服务返回的内容里没有识别结果：${_clip(body)}'),
  };
  return text.trim();
}

String _clip(String text) => text.length <= 300 ? text : '${text.substring(0, 300)}…';

/// 用户按了停止。
class SpeechCancelled implements Exception {
  const SpeechCancelled();
}

/// 识别服务的客户端。
///
/// 与 `LlmClient` 一样**用一个单独的 Dio**：应用访问学校系统的那个挂着 Cookie 罐。
class SpeechClient {
  SpeechClient(this.config, {Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              // 两分钟的录音要先传上去、再等识别完，整次比对话的一块慢得多。
              sendTimeout: const Duration(seconds: 60),
              receiveTimeout: const Duration(seconds: 60),
            ));

  final SpeechConfig config;
  final Dio _dio;

  /// 超过此大小的 WAV 放到后台 isolate 做 base64 与 JSON 组装（百炼格式），
  /// 避免长语音（最长 2 分钟 ~3.8 MB）卡住主线程，同时短语音省去起 isolate 的开销。
  static const _isolateThresholdBytes = 256 * 1024;

  /// 识别一段 WAV。[cancel] 取消时抛 [SpeechCancelled]；服务端不是 200 时抛 [LlmError]，
  /// 带着服务端的原话与状态码。
  Future<String> transcribe(Uint8List wav, {CancelToken? cancel}) async {
    final SpeechRequest request;
    if (config.api == SpeechApi.qwen && wav.length >= _isolateThresholdBytes) {
      final cfg = config;
      request = await Isolate.run(() => buildSpeechRequest(cfg, wav));
    } else {
      request = buildSpeechRequest(config, wav);
    }
    final Response<String> response;
    try {
      response = await _dio.postUri<String>(
        request.uri,
        data: request.body,
        options: Options(
          headers: request.headers,
          responseType: ResponseType.plain,
          // 非 200 也读出响应体：服务端的原话就在里面。
          validateStatus: (_) => true,
        ),
        cancelToken: cancel,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw const SpeechCancelled();
      rethrow;
    }
    final body = response.data ?? '';
    final status = response.statusCode ?? 0;
    if (status != 200) throw LlmError(errorMessageOf(body), status: status, code: errorCodeOf(body));
    return parseTranscript(config.api, body);
  }
}
