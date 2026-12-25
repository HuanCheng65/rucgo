/// 模型服务商：选了就填好接口地址与常用模型。名单由插件登记（`agentProviders`），App 自带的列在
/// [builtinProviders]。
library;

import 'package:dio/dio.dart' show Dio;

import '../l10n/l10n.dart';
import 'llm_client.dart';
import 'model_usage.dart' show UsageRecord;

/// 按设置造一个客户端。接口格式不是 OpenAI Chat Completions 的服务商给自己的。
typedef ModelConnect = ModelConnection Function(LlmConfig config, {Dio? dio, void Function(UsageRecord record)? meter});

class LlmProvider {
  const LlmProvider(
    this.id, {
    required this.label,
    this.baseUrl = '',
    this.model = '',
    this.speechModel = '',
    this.connect = LlmClient.new,
  });

  /// 存在设置里的名字。
  final String id;
  final String Function(L10n l10n) label;
  final String baseUrl;

  /// 默认的模型。只是取不到服务端清单时的兜底，设置页会去拉清单（见 `modelListProvider`）。
  final String model;

  /// 默认的语音识别模型。没有模型可选、不知道有哪些的为空。
  final String speechModel;

  final ModelConnect connect;

  // gpt-4.1-mini 已被 OpenAI 标为弃用；GPT-6 Astra、GPT-6.1 Sol 在 Chat Completions 里不能
  // 调工具，不能当默认。
  static const openai = LlmProvider(
    'openai',
    label: _openai,
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-5.4-mini',
    speechModel: 'gpt-transcribe',
  );

  // DeepSeek 官方文档给的地址不带 /v1；deepseek-chat、deepseek-reasoner 已不在模型清单里。
  static const deepseek = LlmProvider(
    'deepseek',
    label: _deepseek,
    baseUrl: 'https://api.deepseek.com',
    model: 'deepseek-flash',
  );

  // qwen-plus 只收文字，看不了用户发的照片。
  static const qwen = LlmProvider(
    'qwen',
    label: _qwen,
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen3.8-flash',
    speechModel: 'qwen3-asr-flash',
  );

  /// 自己填地址。也是存着的服务商不在名单里（给它的插件停用了）时的那一个。
  static const custom = LlmProvider('custom', label: _custom);

  static String _openai(L10n l10n) => l10n.assistantProviderOpenai;
  static String _deepseek(L10n l10n) => l10n.assistantProviderDeepseek;
  static String _qwen(L10n l10n) => l10n.assistantProviderQwen;
  static String _custom(L10n l10n) => l10n.assistantProviderCustom;
}

const builtinProviders = [LlmProvider.openai, LlmProvider.deepseek, LlmProvider.qwen, LlmProvider.custom];
