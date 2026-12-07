import 'dart:convert';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart' show LlmError;
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/assistant/assistant_labels.dart' show chatFailure;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// 0.1.0-beta.6 按接口地址与模型拼键存「能不能看图」，键不在设置存储的名单里，
/// 一读就抛错：对话中断、模型设置页灰屏。这里用带名单的真存储测。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferencesWithCache prefs;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    prefs = await SharedPreferencesWithCache.create(
      cacheOptions: SharedPreferencesWithCacheOptions(allowList: SettingKeys.all),
    );
  });

  const deepseek = LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'k', model: 'deepseek-flash');
  const other = LlmConfig(baseUrl: 'https://api.openai.com/v1 ', apiKey: 'k', model: 'gpt-5');

  test('reads and writes through the allowlisted store', () async {
    final store = ImageInputStore(prefs);
    expect(store.of(deepseek), ImageInput.unknown);
    expect(store.support(deepseek).sends, isTrue);

    await store.set(deepseek, ImageInput.unsupported);
    await store.set(other, ImageInput.supported);
    expect(store.of(deepseek), ImageInput.unsupported);
    expect(store.support(deepseek).sends, isFalse);
    expect(store.of(other), ImageInput.supported);

    // 存储重开以后还在。
    final reopened = await SharedPreferencesWithCache.create(
      cacheOptions: SharedPreferencesWithCacheOptions(allowList: SettingKeys.all),
    );
    expect(ImageInputStore(reopened).of(deepseek), ImageInput.unsupported);
    expect(ImageInputStore(reopened).of(other), ImageInput.supported);
  });

  test('setting unknown forgets the model, and the key once the table is empty', () async {
    final store = ImageInputStore(prefs);
    await store.set(deepseek, ImageInput.supported);
    await store.set(other, ImageInput.supported);
    await store.set(deepseek, ImageInput.unknown);
    expect(store.of(deepseek), ImageInput.unknown);
    expect(store.of(other), ImageInput.supported);
    await store.set(other, ImageInput.unknown);
    expect(prefs.containsKey(AssistantKeys.imageInput), isFalse);
  });

  test('a rejection from the agent loop is recorded without throwing', () async {
    final store = ImageInputStore(prefs);
    store.support(deepseek).rejected();
    await pumpEventQueue();
    expect(store.of(deepseek), ImageInput.unsupported);
  });

  test('unreadable saved values count as unknown', () async {
    final store = ImageInputStore(prefs);
    await prefs.setString(AssistantKeys.imageInput, 'not json');
    expect(store.of(deepseek), ImageInput.unknown);
    await prefs.setString(AssistantKeys.imageInput, jsonEncode({'https://api.deepseek.com|deepseek-flash': 'maybe'}));
    expect(store.of(deepseek), ImageInput.unknown);
    await prefs.setString(AssistantKeys.imageInput, jsonEncode([1, 2]));
    expect(store.of(deepseek), ImageInput.unknown);
    // 读不懂的表照样能被新的结果盖掉。
    await store.set(deepseek, ImageInput.supported);
    expect(store.of(deepseek), ImageInput.supported);
  });

  test('an app error in the chat shows no raw exception text', () {
    final l10n = lookupL10n(const Locale('zh'));
    final text = chatFailure(
      l10n,
      ArgumentError.value('assistant.imageInput.x', null, 'is not included in the allowlist'),
    );
    expect(text, l10n.assistantFailedUnexpected);
    expect(text, isNot(contains('allowlist')));
    expect(chatFailure(l10n, const LlmError('bad request', status: 400)), contains('bad request'));
  });
}
