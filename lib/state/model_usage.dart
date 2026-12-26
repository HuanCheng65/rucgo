/// 模型用量：账存在哪、价格、余额、每月用量提醒。账怎么记见 `agent/model_usage.dart`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../agent/llm_client.dart' show LlmConfig;
import '../agent/model_prices.dart';
import '../agent/model_usage.dart';
import '../net/traffic.dart';
import '../update/manifest.dart' show updateBaseUrl;
import 'assistant.dart' show assistantClockProvider;
import 'assistant_config.dart';
import 'dependencies.dart';

abstract final class ModelUsageKeys {
  /// 从更新渠道取来的价格表，原文。
  static const prices = 'modelUsage.prices';

  /// 上次去取是哪天。
  static const pricesChecked = 'modelUsage.pricesChecked';

  /// 用户自己填的价格。
  static const ownPrices = 'modelUsage.ownPrices';

  /// 每月用到多少元时提醒。没有就是不提醒。
  static const cap = 'modelUsage.cap';

  /// 哪个月、哪一档提醒过了，如 `2026-12:20`。
  static const capTold = 'modelUsage.capTold';

  static const all = {prices, pricesChecked, ownPrices, cap, capTold};
}

/// 前台、后台、迷你应用共用的那本账。
final appModelUsage = ModelUsageLog(
  () async => Directory('${(await getApplicationSupportDirectory()).path}/model-usage'),
);

final modelUsageLogProvider = Provider<ModelUsageLog>((ref) => appModelUsage, name: 'modelUsageLog');

/// 记一笔，记完看要不要提醒。
final usageMeterProvider = Provider<void Function(UsageRecord record)>((ref) {
  final ledger = ref.watch(modelUsageLogProvider);
  return (record) => unawaited(() async {
    await ledger.add(record);
    if (!ref.mounted) return;
    ref.invalidate(usageMonthProvider);
    try {
      await remindOfUsage(ref.container);
    } on Object catch (error, stack) {
      log('用量提醒没发出去', name: 'model_usage', error: error, stackTrace: stack);
    }
  }());
}, name: 'usageMeter');

/// 某个月的账（给那个月的 1 日）。
final usageMonthProvider = FutureProvider.autoDispose.family<List<UsageRecord>, DateTime>(
  (ref, month) => ref.watch(modelUsageLogProvider).month(month),
  name: 'usageMonth',
);

/// 最早记到哪个月。
final usageFirstProvider = FutureProvider.autoDispose<DateTime?>(
  (ref) => ref.watch(modelUsageLogProvider).first(),
  name: 'usageFirst',
);

/// 随应用带的价格表，原文。测试里换成直接读文件的。
final bundledPricesProvider = Provider<Future<String> Function()>(
  (ref) => () => rootBundle.loadString('assets/model/prices.json'),
  name: 'bundledPrices',
);

/// 取更新渠道上的价格表，原文；没有为空。测试里换成假的。
final priceSourceProvider = Provider<Future<String?> Function()>((ref) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    responseType: ResponseType.plain,
  ))..httpClientAdapter = MeteredAdapter(TrafficUse.web);
  ref.onDispose(dio.close);
  return () async {
    try {
      return (await dio.get<String>('$updateBaseUrl/model-prices.json')).data;
    } on DioException {
      // 取不到就接着用手上那份，明天再试。
      return null;
    }
  };
}, name: 'priceSource');

final modelPricesProvider = AsyncNotifierProvider<ModelPricesNotifier, PriceBook>(
  ModelPricesNotifier.new,
  name: 'modelPrices',
);

class ModelPricesNotifier extends AsyncNotifier<PriceBook> {
  @override
  Future<PriceBook> build() async {
    final prefs = ref.watch(preferencesProvider);
    var book = PriceBook.fromJson(jsonDecode(await ref.watch(bundledPricesProvider)()));
    if (_read(prefs.getString(ModelUsageKeys.prices)) case final saved? when saved.updated.compareTo(book.updated) > 0) {
      book = saved;
    }
    final own = prefs.getString(ModelUsageKeys.ownPrices);
    unawaited(_refresh());
    return own == null ? book : book.withOwn(PriceBook.ownFromJson(jsonDecode(own)));
  }

  static PriceBook? _read(String? text) {
    if (text == null) return null;
    try {
      return PriceBook.fromJson(jsonDecode(text));
    } on FormatException catch (error) {
      log('取来的价格表读不懂', name: 'model_usage', error: error);
      return null;
    }
  }

  /// 一天取一次。有更新的下次就用上。
  Future<void> _refresh() async {
    final prefs = ref.read(preferencesProvider);
    final now = DateTime.now();
    final today = '${now.year}-${now.month}-${now.day}';
    if (prefs.getString(ModelUsageKeys.pricesChecked) == today) return;
    final text = await ref.read(priceSourceProvider)();
    if (text == null) return;
    await prefs.setString(ModelUsageKeys.pricesChecked, today);
    final fresh = _read(text);
    if (fresh == null || prefs.getString(ModelUsageKeys.prices) == text) return;
    await prefs.setString(ModelUsageKeys.prices, text);
    if (ref.mounted) ref.invalidateSelf();
  }

  /// 用户填一个模型的价格；给空就恢复成价格表里的。
  Future<void> setOwn(String host, String model, ModelPrice? price) async {
    final prefs = ref.read(preferencesProvider);
    final saved = prefs.getString(ModelUsageKeys.ownPrices);
    final own = saved == null ? <String, ModelPrice>{} : PriceBook.ownFromJson(jsonDecode(saved));
    final key = PriceBook.keyOf(host, model);
    price == null ? own.remove(key) : own[key] = price;
    await prefs.setString(ModelUsageKeys.ownPrices, jsonEncode({for (final e in own.entries) e.key: e.value.toJson()}));
    state = AsyncData((await future).withOwn(own));
  }
}

/// 账户余额。
class ModelBalance {
  const ModelBalance(this.amount, {required this.dollars});

  final double amount;
  final bool dollars;
}

/// 查 [config] 那个账户的余额；服务不提供的为空。只有 DeepSeek 能用 API Key 查
/// （api-docs.deepseek.com/api/get-user-balance）。
Future<ModelBalance?> readBalance(LlmConfig config, Dio dio) async {
  if (!hasBalance(config)) return null;
  final response = await dio.get<Map<String, dynamic>>(
    'https://api.deepseek.com/user/balance',
    options: Options(headers: {'Authorization': 'Bearer ${config.apiKey.trim()}'}),
  );
  return parseBalance(response.data);
}

bool hasBalance(LlmConfig config) =>
    config.complete && Uri.tryParse(config.baseUrl.trim())?.host == 'api.deepseek.com';

ModelBalance? parseBalance(Object? json) {
  if (json case {'balance_infos': final List<Object?> infos}) {
    final all = [
      for (final i in infos)
        if (i case {'currency': final String currency, 'total_balance': final String total})
          if (double.tryParse(total) case final amount?) ModelBalance(amount, dollars: currency == 'USD'),
    ];
    // 人民币、美元两个账户都有时，给有钱的那个。
    return all.where((b) => b.amount > 0).firstOrNull ?? all.firstOrNull;
  }
  return null;
}

final modelBalanceProvider = FutureProvider.autoDispose<ModelBalance?>((ref) async {
  final config = await ref.watch(assistantConfigProvider.future);
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
  ))..httpClientAdapter = MeteredAdapter(TrafficUse.model);
  ref.onDispose(dio.close);
  return readBalance(config.llm, dio);
}, name: 'modelBalance', retry: (_, _) => null);

/// 每月用到多少元时提醒；空是不提醒。
final usageCapProvider = NotifierProvider<UsageCap, int?>(UsageCap.new, name: 'usageCap');

class UsageCap extends Notifier<int?> {
  static const choices = [5, 10, 20, 50, 100];

  @override
  int? build() => ref.watch(preferencesProvider).getInt(ModelUsageKeys.cap);

  Future<void> set(int? yuan) async {
    state = yuan;
    final prefs = ref.read(preferencesProvider);
    yuan == null ? await prefs.remove(ModelUsageKeys.cap) : await prefs.setInt(ModelUsageKeys.cap, yuan);
  }
}

/// 本月花的到了提醒的那一档就发一条，一个月一档只发一次。
Future<void> remindOfUsage(ProviderContainer c) async {
  final prefs = c.read(preferencesProvider);
  final cap = prefs.getInt(ModelUsageKeys.cap);
  if (cap == null) return;
  final now = c.read(assistantClockProvider)();
  final told = '${now.year}-${now.month}:$cap';
  if (prefs.getString(ModelUsageKeys.capTold) == told) return;
  final prices = await c.read(modelPricesProvider.future);
  final records = await c.read(modelUsageLogProvider).month(DateTime(now.year, now.month));
  double sum(Iterable<UsageRecord> of) => of.fold(0, (sum, r) => sum + (prices.costOf(r) ?? 0));
  if (sum(records) < cap) return;
  final automatic = sum(records.where((r) => r.use.kind.automatic));
  if (await c.read(reminderSchedulerProvider).notifyUsage(cap: cap, automatic: automatic)) await prefs.setString(ModelUsageKeys.capTold, told);
}
