/// 助手的语音输入：识别服务的设置、录音与识别的那一次过程。
///
/// 录音只发给所选的识别服务，识别完就丢掉，不写进本机的任何地方。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart' show BaseOptions, CancelToken, Dio;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/model_usage.dart';
import '../net/traffic.dart';
import 'model_usage.dart' show usageMeterProvider;
import '../voice/speech_client.dart';
import '../voice/wav.dart' show wavSeconds;
import '../voice/voice_recorder.dart';
import '../voice/voice_session.dart';
import 'assistant.dart';
import 'dependencies.dart';

/// 识别服务。默认与对话用同一个服务（同一个接口地址与 API Key）。
enum VoiceService {
  same,
  openai,
  deepseek,
  qwen,
  custom;

  /// 单独选的服务对应的对话服务商预设，取它的接口地址。
  LlmProvider? get llm => switch (this) {
        same => null,
        openai => LlmProvider.openai,
        deepseek => LlmProvider.deepseek,
        qwen => LlmProvider.qwen,
        custom => LlmProvider.custom,
      };
}

abstract final class VoiceKeys {
  static const service = 'assistant.voice.service';
  static const baseUrl = 'assistant.voice.baseUrl';
  static const model = 'assistant.voice.model';

  /// 单独选过的各服务上次填的，见 [ServiceBook]。
  static const services = 'assistant.voice.services';

  /// 安全存储里的键。
  static const apiKey = 'assistant.voice.apiKey';

  static const all = {service, baseUrl, model, services};
}

/// 语音输入的设置。选「与对话相同」时 [baseUrl]、[apiKey] 不用，取对话的。
class VoiceConfig {
  const VoiceConfig({required this.service, required this.baseUrl, required this.apiKey, this.model});

  final VoiceService service;
  final String baseUrl;
  final String apiKey;

  /// 识别模型。为空是那一家默认的（[LlmProvider.speechModel]）：与对话相同时随对话的
  /// 服务商变，所以不在读设置时就定下来。
  final String? model;

  /// 实际用的识别模型。[chat] 是对话的服务商，与对话相同时按它取默认的。
  String modelFor(LlmProvider chat) => model ?? (service.llm ?? chat).speechModel;

  /// 实际发给哪里。
  SpeechConfig resolve(AssistantConfig chat) => service == VoiceService.same
      ? SpeechConfig(baseUrl: chat.llm.baseUrl, apiKey: chat.llm.apiKey, model: modelFor(chat.provider))
      : SpeechConfig(baseUrl: baseUrl, apiKey: apiKey, model: modelFor(chat.provider));
}

final voiceConfigProvider =
    AsyncNotifierProvider<VoiceConfigNotifier, VoiceConfig>(VoiceConfigNotifier.new, name: 'voiceConfig');

class VoiceConfigNotifier extends AsyncNotifier<VoiceConfig> {
  @override
  Future<VoiceConfig> build() async {
    final prefs = ref.watch(preferencesProvider);
    final saved = prefs.getString(VoiceKeys.service);
    final service = saved == null
        ? VoiceService.same
        : VoiceService.values.firstWhere((s) => s.name == saved,
            orElse: () => throw StateError('存的语音识别服务是「$saved」，不认得'));
    // 不看对话的设置：那边一存，这里就得重读，设置页会整页重建。与对话相同时的
    // 默认模型由 [VoiceConfig.modelFor] 到用的时候再按对话的服务商取。
    final key = await ref.watch(secretStoreProvider).read(VoiceKeys.apiKey);
    return VoiceConfig(
      service: service,
      baseUrl: prefs.getString(VoiceKeys.baseUrl) ?? service.llm?.baseUrl ?? '',
      apiKey: key ?? '',
      model: prefs.getString(VoiceKeys.model),
    );
  }

  ServiceBook get _book => ServiceBook(ref.read(preferencesProvider), ref.read(secretStoreProvider),
      table: VoiceKeys.services, secret: VoiceKeys.apiKey);

  /// 这个服务上次单独填的，没填过为空。
  Future<ServiceEntry?> lastFor(VoiceService service) => _book.read(service.name);

  Future<void> save(VoiceConfig config) async {
    final prefs = ref.read(preferencesProvider);
    final secrets = ref.read(secretStoreProvider);
    final book = _book;
    await prefs.setString(VoiceKeys.service, config.service.name);
    await prefs.setString(VoiceKeys.baseUrl, config.baseUrl.trim());
    await switch (config.model) {
      null => prefs.remove(VoiceKeys.model),
      final model => prefs.setString(VoiceKeys.model, model.trim()),
    };
    await secrets.write(VoiceKeys.apiKey, config.apiKey.trim());
    state = AsyncData(config);
    // 与对话相同时这几项不是它自己的，不记。
    if (config.service == VoiceService.same) return;
    await book.write(config.service.name, (baseUrl: config.baseUrl, apiKey: config.apiKey, model: config.model));
  }
}

/// 此刻语音输入实际用的识别服务。
final speechConfigProvider = FutureProvider<SpeechConfig>((ref) async {
  final chat = await ref.watch(assistantConfigProvider.future);
  final voice = await ref.watch(voiceConfigProvider.future);
  return voice.resolve(chat);
}, name: 'speechConfig');

/// 录音。测试里换成假的。
final voiceRecorderProvider = Provider<VoiceRecorder>((ref) {
  final recorder = RecordVoiceRecorder();
  ref.onDispose(() => unawaited(recorder.dispose()));
  return recorder;
}, name: 'voiceRecorder');

/// 语音识别复用的独立 Dio（不挂学校 Cookie 罐），避免每次识别都新建连接池。
final _speechDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    sendTimeout: const Duration(seconds: 60),
    receiveTimeout: const Duration(seconds: 60),
  ))..httpClientAdapter = MeteredAdapter(TrafficUse.model);
  ref.onDispose(dio.close);
  return dio;
}, name: 'speechDio');

/// 识别一段 WAV。[CancelToken] 取消时抛 [SpeechCancelled]。
typedef SpeechTranscriber = Future<String> Function(SpeechConfig config, Uint8List wav, CancelToken cancel);

/// 识别。测试里换成假的。
final speechTranscriberProvider = Provider<SpeechTranscriber>(
  (ref) {
    final dio = ref.watch(_speechDioProvider);
    final meter = ref.watch(usageMeterProvider);
    return (config, wav, cancel) async {
      final text = await SpeechClient(config, dio: dio).transcribe(wav, cancel: cancel);
      meter(UsageRecord(
        at: DateTime.now(),
        use: const ModelUse(ModelUseKind.voice),
        host: config.endpoint.host,
        model: config.model.trim(),
        seconds: wavSeconds(wav),
      ));
      return text;
    };
  },
  name: 'speechTranscriber',
);

/// 这一次语音输入。输入条与底栏圆钮共用，见 [VoiceSession]。
final voiceSessionProvider = Provider<VoiceSession>((ref) {
  final session = VoiceSession(
    recorder: ref.watch(voiceRecorderProvider),
    config: () => ref.read(speechConfigProvider.future),
    transcribe: ref.watch(speechTranscriberProvider),
    haptic: HapticFeedback.selectionClick,
  );
  ref.onDispose(session.dispose);
  return session;
}, name: 'voiceSession');
