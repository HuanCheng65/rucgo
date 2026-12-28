/// 助手的模型服务配置、API Key 安全存储、记忆存储与图片输入支持状态。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:dio/dio.dart' show BaseOptions, Dio;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart' show SharedPreferencesWithCache;

import '../agent/agent_run.dart' show ServiceModel;
import '../agent/intent_check.dart';
import '../agent/llm_client.dart';
import '../agent/llm_provider.dart';
import '../agent/tool.dart';
import '../net/traffic.dart';
import '../net/zipped_requests.dart';
import '../plugins/agent_services.dart' show agentProviders;
import 'dependencies.dart';
import 'model_usage.dart' show usageMeterProvider;
import 'plugins.dart';

export '../agent/llm_provider.dart' show LlmProvider;

/// 存在设置里的几项。API Key 不在这里，在系统的安全存储里。
abstract final class AssistantKeys {
  static const provider = 'assistant.provider';
  static const baseUrl = 'assistant.baseUrl';
  static const model = 'assistant.model';

  /// 各服务商上次填的接口地址与模型（见 [ServiceBook]），换回来时照旧。
  static const services = 'assistant.services';
  static const thinking = 'assistant.thinking';
  /// 以前「使用记忆」存在这里，现在由记忆插件自己存，启动时搬过去。
  static const memory = 'assistant.memory';

  /// 各模型能不能看图，一个键存整张表（见 [ImageInputStore]）。设置存储只认名单里的
  /// 键，所以不能按接口地址与模型拼键。
  static const imageInput = 'assistant.imageInput';

  /// 已经看过「照片和文件会发送至你设置的模型服务」。
  static const attachNotice = 'assistant.attachNotice';

  /// 安全存储里的键。
  static const apiKey = 'assistant.apiKey';

  static const all = {provider, baseUrl, model, services, thinking, memory, imageInput, attachNotice};
}

class AssistantConfig {
  const AssistantConfig({required this.provider, required this.llm});

  final LlmProvider provider;
  final LlmConfig llm;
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

/// 一家服务商填过的连接。
typedef ServiceEntry = ({String baseUrl, String apiKey, String? model});

/// 按服务商记着各自填过的地址、Key 与模型：换走再换回来不用重填，也不会把一家的 Key 发给
/// 另一家。此刻用的那份另外存在原来的几个键里，这里只管换服务商时存取。
///
/// 地址与模型在设置里一个键存整张表，Key 在安全存储里按服务商各一个键。
class ServiceBook {
  const ServiceBook(this._prefs, this._secrets, {required this.table, required this.secret});

  final SharedPreferencesWithCache _prefs;
  final SecretStore _secrets;

  /// 设置里存表的键。
  final String table;

  /// 安全存储里的键的开头，后面接服务商。
  final String secret;

  Map<String, dynamic> _table() => switch (_prefs.getString(table)) {
        null => {},
        final raw => jsonDecode(raw) as Map<String, dynamic>,
      };

  /// 没填过为空。
  Future<ServiceEntry?> read(String id) async {
    final saved = _table()[id] as Map<String, dynamic>?;
    if (saved == null) return null;
    return (
      baseUrl: saved['baseUrl'] as String,
      apiKey: await _secrets.read('$secret.$id') ?? '',
      model: saved['model'] as String?,
    );
  }

  Future<void> write(String id, ServiceEntry entry) async {
    await _prefs.setString(
      table,
      jsonEncode({..._table(), id: {'baseUrl': entry.baseUrl.trim(), 'model': ?entry.model?.trim()}}),
    );
    await _secrets.write('$secret.$id', entry.apiKey.trim());
  }
}

/// 读存下的模型设置。后台 isolate（迷你应用调模型）没有 Riverpod，也用它。[providers] 是登记着的服务商。
Future<AssistantConfig> readAssistantConfig(
  SharedPreferencesWithCache prefs,
  SecretStore secrets, {
  List<LlmProvider> providers = builtinProviders,
}) async {
  final saved = prefs.getString(AssistantKeys.provider);
  final provider = saved == null
      ? LlmProvider.deepseek
      : providers.firstWhere((p) => p.id == saved, orElse: () => LlmProvider.custom);
  final savedThinking = prefs.getString(AssistantKeys.thinking);
  final thinking = savedThinking == null
      ? ThinkingEffort.auto
      : ThinkingEffort.values.firstWhere((e) => e.name == savedThinking,
          orElse: () => throw StateError('存的思考强度是「$savedThinking」，不认得'));
  final key = await secrets.read(AssistantKeys.apiKey);
  return AssistantConfig(
    provider: provider,
    llm: LlmConfig(
      baseUrl: prefs.getString(AssistantKeys.baseUrl) ?? provider.baseUrl,
      apiKey: key ?? '',
      model: prefs.getString(AssistantKeys.model) ?? provider.model,
      thinking: thinking,
      provider: provider.id,
    ),
  );
}

final assistantConfigProvider =
    AsyncNotifierProvider<AssistantConfigNotifier, AssistantConfig>(AssistantConfigNotifier.new, name: 'assistantConfig');

class AssistantConfigNotifier extends AsyncNotifier<AssistantConfig> {
  @override
  Future<AssistantConfig> build() => readAssistantConfig(
        ref.watch(preferencesProvider),
        ref.watch(secretStoreProvider),
        providers: ref.watch(llmProvidersProvider),
      );

  ServiceBook get _book => ServiceBook(ref.read(preferencesProvider), ref.read(secretStoreProvider),
      table: AssistantKeys.services, secret: AssistantKeys.apiKey);

  /// 这家上次填的，没填过为空。
  Future<ServiceEntry?> lastFor(LlmProvider provider) => _book.read(provider.id);

  Future<void> save(AssistantConfig config) async {
    final prefs = ref.read(preferencesProvider);
    final secrets = ref.read(secretStoreProvider);
    final book = _book;
    await prefs.setString(AssistantKeys.provider, config.provider.id);
    await prefs.setString(AssistantKeys.baseUrl, config.llm.baseUrl.trim());
    await prefs.setString(AssistantKeys.model, config.llm.model.trim());
    await prefs.setString(AssistantKeys.thinking, config.llm.thinking.name);
    await secrets.write(AssistantKeys.apiKey, config.llm.apiKey.trim());
    state = AsyncData(config);
    await book.write(
        config.provider.id, (baseUrl: config.llm.baseUrl, apiKey: config.llm.apiKey, model: config.llm.model));
  }
}

/// 模型客户端共用的独立 Dio（不挂学校 Cookie 罐），复用 TCP/TLS 连接池，容器销毁时关闭。
final _llmDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 90),
  ))..httpClientAdapter = ZippedRequests(MeteredAdapter(TrafficUse.model));
  ref.onDispose(dio.close);
  return dio;
}, name: 'llmDio');

/// 登记着的模型服务商，插件变了跟着变。
final llmProvidersProvider = Provider<List<LlmProvider>>((ref) {
  ref.watch(serviceRevisionProvider(agentProviders));
  return ref.watch(pluginKernelProvider).get(agentProviders, null);
}, name: 'llmProviders');

/// 按设置里选的服务商连过去。
final _connectProvider = Provider<ModelConnection Function(LlmConfig)>((ref) {
  final dio = ref.watch(_llmDioProvider);
  final meter = ref.watch(usageMeterProvider);
  return (config) {
    final provider = ref.read(llmProvidersProvider).where((p) => p.id == config.provider).firstOrNull;
    return (provider ?? LlmProvider.custom).connect(config, dio: dio, meter: meter);
  };
}, name: 'connectModel');

/// 按设置造一个模型客户端。测试里换成假的。
final chatModelFactoryProvider = Provider<ChatModel Function(LlmConfig)>(
  (ref) => ref.watch(_connectProvider),
  name: 'chatModelFactory',
);

/// 对话以外单独问模型一次（整理待办、改邮件、认图里的日程）用的模型。照样经过 [agentModel]：换掉它、
/// 包住它的插件对这些也管用。
final singleModelProvider = Provider<ChatModel Function(LlmConfig)>(
  (ref) => (config) => ServiceModel.single(ref.read(pluginKernelProvider), ref.read(chatModelFactoryProvider)(config)),
  name: 'singleModel',
);

/// 按设置造一个核对模型的客户端（见 `intent_check.dart`）。测试里换成假的。
final checkModelFactoryProvider = Provider<CheckModel Function(LlmConfig)>(
  (ref) => ref.watch(_connectProvider),
  name: 'checkModelFactory',
);

/// 取设置里那个模型的上下文窗口（模型清单里没写为空）。测试里换成假的。
final contextWindowProvider = Provider<Future<int?> Function(LlmConfig)>(
  (ref) {
    final connect = ref.watch(_connectProvider);
    return (config) => connect(config).contextWindow();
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

/// 发过一次照片或文件了：不再提示会发送至模型服务。
final attachNoticeProvider = NotifierProvider<AttachNotice, bool>(AttachNotice.new, name: 'attachNotice');

class AttachNotice extends Notifier<bool> {
  @override
  bool build() => ref.watch(preferencesProvider).getBool(AssistantKeys.attachNotice) ?? false;

  void seen() {
    if (state) return;
    state = true;
    unawaited(ref.read(preferencesProvider).setBool(AssistantKeys.attachNotice, true));
  }
}

final imageInputStoreProvider = Provider<ImageInputStore>(
  (ref) => ImageInputStore(ref.watch(preferencesProvider)),
  name: 'imageInputStore',
);

/// 取服务端的模型清单。测试里换成假的。
final modelListProvider = Provider<Future<List<String>> Function(LlmConfig)>(
  (ref) {
    final connect = ref.watch(_connectProvider);
    return (config) => connect(config).models();
  },
  name: 'modelList',
);

