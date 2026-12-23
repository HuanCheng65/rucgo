/// 助手的模型服务配置、API Key 安全存储、记忆存储与图片输入支持状态。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:dio/dio.dart' show BaseOptions, Dio;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart' show SharedPreferencesWithCache;

import '../agent/intent_check.dart';
import '../agent/llm_client.dart';
import '../agent/memory.dart';
import '../agent/tool.dart';
import 'dependencies.dart';
import 'model_usage.dart' show usageMeterProvider;

/// 服务商的预设：选了就填好接口地址与常用模型。模型只是取不到服务端清单时的兜底，
/// 设置页会去拉清单（见 `modelListProvider`）。
enum LlmProvider {
  // gpt-4.1-mini 已被 OpenAI 标为弃用；GPT-6 Astra、GPT-6.1 Sol 在 Chat Completions 里不能
  // 调工具，不能当默认。
  openai('https://api.openai.com/v1', 'gpt-5.4-mini'),
  // DeepSeek 官方文档给的地址不带 /v1；deepseek-chat、deepseek-reasoner 已不在模型清单里。
  deepseek('https://api.deepseek.com', 'deepseek-flash'),
  qwen('https://dashscope.aliyuncs.com/compatible-mode/v1', 'qwen-plus'),
  custom('', '');

  const LlmProvider(this.baseUrl, this.model);

  final String baseUrl;
  final String model;
}

/// 存在设置里的几项。API Key 不在这里，在系统的安全存储里。
abstract final class AssistantKeys {
  static const provider = 'assistant.provider';
  static const baseUrl = 'assistant.baseUrl';
  static const model = 'assistant.model';
  static const thinking = 'assistant.thinking';
  static const memory = 'assistant.memory';

  /// 各模型能不能看图，一个键存整张表（见 [ImageInputStore]）。设置存储只认名单里的
  /// 键，所以不能按接口地址与模型拼键。
  static const imageInput = 'assistant.imageInput';

  /// 安全存储里的键。
  static const apiKey = 'assistant.apiKey';

  static const all = {provider, baseUrl, model, thinking, memory, imageInput};
}

class AssistantConfig {
  const AssistantConfig({required this.provider, required this.llm, this.memory = true});

  final LlmProvider provider;
  final LlmConfig llm;

  /// 使用记忆：每一问带上「关于你」索引，给模型记忆与检索对话记录的工具。关掉以后
  /// 这些都没有，已经记下的留着，再打开还在。对话记录存不存另由对话记录设置管。
  final bool memory;
}

/// 放 API Key 的地方。测试里换成内存里的一张表。
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

class _SystemSecretStore implements SecretStore {
  const _SystemSecretStore();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String? value) =>
      value == null || value.isEmpty ? _storage.delete(key: key) : _storage.write(key: key, value: value);
}

final secretStoreProvider = Provider<SecretStore>((ref) => systemSecretStore, name: 'secretStore');

/// 系统的安全存储（安卓 Keystore）。
const SecretStore systemSecretStore = _SystemSecretStore();

/// 读存下的模型设置。后台 isolate（迷你应用调模型）没有 Riverpod，也用它。
Future<AssistantConfig> readAssistantConfig(SharedPreferencesWithCache prefs, SecretStore secrets) async {
  final saved = prefs.getString(AssistantKeys.provider);
  final provider = saved == null
      ? LlmProvider.deepseek
      : LlmProvider.values.firstWhere((p) => p.name == saved,
          orElse: () => throw StateError('存的模型服务商是「$saved」，不认得'));
  final savedThinking = prefs.getString(AssistantKeys.thinking);
  final thinking = savedThinking == null
      ? ThinkingEffort.auto
      : ThinkingEffort.values.firstWhere((e) => e.name == savedThinking,
          orElse: () => throw StateError('存的思考强度是「$savedThinking」，不认得'));
  final key = await secrets.read(AssistantKeys.apiKey);
  return AssistantConfig(
    provider: provider,
    memory: prefs.getBool(AssistantKeys.memory) ?? true,
    llm: LlmConfig(
      baseUrl: prefs.getString(AssistantKeys.baseUrl) ?? provider.baseUrl,
      apiKey: key ?? '',
      model: prefs.getString(AssistantKeys.model) ?? provider.model,
      thinking: thinking,
    ),
  );
}

final assistantConfigProvider =
    AsyncNotifierProvider<AssistantConfigNotifier, AssistantConfig>(AssistantConfigNotifier.new, name: 'assistantConfig');

class AssistantConfigNotifier extends AsyncNotifier<AssistantConfig> {
  @override
  Future<AssistantConfig> build() =>
      readAssistantConfig(ref.watch(preferencesProvider), ref.watch(secretStoreProvider));


  Future<void> save(AssistantConfig config) async {
    final prefs = ref.read(preferencesProvider);
    await prefs.setString(AssistantKeys.provider, config.provider.name);
    await prefs.setString(AssistantKeys.baseUrl, config.llm.baseUrl.trim());
    await prefs.setString(AssistantKeys.model, config.llm.model.trim());
    await prefs.setString(AssistantKeys.thinking, config.llm.thinking.name);
    await prefs.setBool(AssistantKeys.memory, config.memory);
    await ref.read(secretStoreProvider).write(AssistantKeys.apiKey, config.llm.apiKey.trim());
    state = AsyncData(config);
  }
}

/// 记忆存在哪，在 `AppServices` 里按应用数据目录给。测试里换成内存里的。
final assistantMemoryProvider = Provider<MemoryStore>(
  (ref) => throw UnimplementedError('assistantMemoryProvider 要在 AppServices 里给'),
  name: 'assistantMemory',
);

/// 全部记忆，设置页列出来用。记忆的工具改过以后由对话作废它。
final memoryEntriesProvider = FutureProvider.autoDispose<List<MemoryEntry>>(
  (ref) => ref.watch(assistantMemoryProvider).all(),
  name: 'memoryEntries',
);

/// 模型客户端共用的独立 Dio（不挂学校 Cookie 罐），复用 TCP/TLS 连接池，容器销毁时关闭。
final _llmDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 90),
  ));
  ref.onDispose(dio.close);
  return dio;
}, name: 'llmDio');

/// 按设置造一个模型客户端。测试里换成假的。
final chatModelFactoryProvider = Provider<ChatModel Function(LlmConfig)>(
  (ref) {
    final dio = ref.watch(_llmDioProvider);
    final meter = ref.watch(usageMeterProvider);
    return (config) => LlmClient(config, dio: dio, meter: meter);
  },
  name: 'chatModelFactory',
);

/// 按设置造一个核对模型的客户端（见 `intent_check.dart`）。测试里换成假的。
final checkModelFactoryProvider = Provider<CheckModel Function(LlmConfig)>(
  (ref) {
    final dio = ref.watch(_llmDioProvider);
    final meter = ref.watch(usageMeterProvider);
    return (config) => LlmClient(config, dio: dio, meter: meter);
  },
  name: 'checkModelFactory',
);

/// 取设置里那个模型的上下文窗口（模型清单里没写为空）。测试里换成假的。
final contextWindowProvider = Provider<Future<int?> Function(LlmConfig)>(
  (ref) {
    final dio = ref.watch(_llmDioProvider);
    return (config) => LlmClient(config, dio: dio).contextWindow();
  },
  name: 'contextWindow',
);

/// 一个模型能不能看图（图片输入）。
enum ImageInput { unknown, supported, unsupported }

/// 各模型能不能看图，按接口地址与模型记在设置里：设置页「测试连接」时检测、可以手动改；
/// 对话里带图的请求被拒时记为不能（见 `AgentLoop`）。
class ImageInputStore {
  const ImageInputStore(this._prefs);

  final SharedPreferencesWithCache _prefs;

  /// 表里的键：接口地址与模型。
  static String _entry(LlmConfig config) => '${config.baseUrl.trim()}|${config.model.trim()}';

  /// 存的整张表。读不懂的当没存过：这只是个检测结果，丢了下次测试连接或被拒时会重记。
  Map<String, String> _table() {
    final raw = _prefs.getString(AssistantKeys.imageInput);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final MapEntry(:key, :value) in decoded.entries)
          if (key is String && value is String) key: value,
      };
    } on FormatException {
      return {};
    }
  }

  ImageInput of(LlmConfig config) {
    final saved = _table()[_entry(config)];
    return ImageInput.values.firstWhere((v) => v.name == saved && v != ImageInput.unknown,
        orElse: () => ImageInput.unknown);
  }

  Future<void> set(LlmConfig config, ImageInput value) {
    final table = _table();
    if (value == ImageInput.unknown) {
      table.remove(_entry(config));
    } else {
      table[_entry(config)] = value.name;
    }
    return table.isEmpty
        ? _prefs.remove(AssistantKeys.imageInput)
        : _prefs.setString(AssistantKeys.imageInput, jsonEncode(table));
  }

  /// 交给对话循环与工具的那一份。
  ImageSupport support(LlmConfig config) => _StoredImageSupport(this, config);
}

class _StoredImageSupport implements ImageSupport {
  _StoredImageSupport(this._store, this._config);

  final ImageInputStore _store;
  final LlmConfig _config;

  @override
  bool get sends => _store.of(_config) != ImageInput.unsupported;

  @override
  void rejected() => unawaited(_store.set(_config, ImageInput.unsupported));
}

final imageInputStoreProvider = Provider<ImageInputStore>(
  (ref) => ImageInputStore(ref.watch(preferencesProvider)),
  name: 'imageInputStore',
);

/// 取服务端的模型清单。测试里换成假的。
final modelListProvider = Provider<Future<List<String>> Function(LlmConfig)>(
  (ref) {
    final dio = ref.watch(_llmDioProvider);
    return (config) => LlmClient(config, dio: dio).models();
  },
  name: 'modelList',
);

