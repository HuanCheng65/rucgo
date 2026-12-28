import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/mcp/mcp.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/mcp.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/ui/assistant/assistant_model_page.dart';
import 'package:rucgo/ui/assistant/mcp_server_page.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

/// 升级前的用户存着的样子：只有此刻用的那一份。
MemoryPrefs _oldPrefs() => MemoryPrefs({
      AssistantKeys.provider: 'deepseek',
      AssistantKeys.baseUrl: 'https://api.deepseek.com',
      AssistantKeys.model: 'deepseek-v4-pro',
    });

void main() {
  late MemoryPrefs prefs;
  late MemorySecrets secrets;

  setUp(() {
    prefs = _oldPrefs();
    secrets = MemorySecrets()..values[AssistantKeys.apiKey] = 'sk-deep';
  });

  Future<void> frames(WidgetTester tester, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<ProviderContainer> show(
    WidgetTester tester,
    Widget page, {
    ScriptedModel? model,
    Future<List<String>> Function(LlmConfig)? models,
    McpConnector? connect,
  }) async {
    tester.view
      ..physicalSize = const Size(390 * 3, 1400 * 3)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        secretStoreProvider.overrideWithValue(secrets),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        speechTranscriberProvider.overrideWithValue((_, _, _) async => '明天有什么课'),
        if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
        if (connect != null) mcpConnectorProvider.overrideWithValue(connect),
        modelListProvider.overrideWithValue(models ?? (_) async => throw const LlmError('offline')),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await frames(tester);
    return container;
  }

  Finder field(int i) => find.byType(TextField).at(i);
  String text(WidgetTester tester, int i) => tester.widget<TextField>(field(i)).controller!.text;
  Future<void> fill(WidgetTester tester, int i, String value) async {
    await tester.enterText(field(i), value);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await frames(tester);
  }

  test('贴进来的地址：补 https://，去掉多贴的接口路径与末尾的斜杠', () {
    expect(tidyBaseUrl(' api.deepseek.com '), 'https://api.deepseek.com');
    expect(tidyBaseUrl('https://a.example/v1/chat/completions'), 'https://a.example/v1');
    expect(tidyBaseUrl('https://a.example/v1/audio/transcriptions'), 'https://a.example/v1');
    expect(tidyBaseUrl('http://192.168.1.2:8000/v1'), 'http://192.168.1.2:8000/v1');
    expect(tidyBaseUrl(''), '');
    expect(tidyMcpUrl('mcp.example.com/mcp'), 'https://mcp.example.com/mcp');
    expect(tidyMcpUrl(''), '');
  });

  test('升级：原来的设置不变；换走再换回来，地址、Key、模型都还在，Key 不进设置', () async {
    final c = ProviderContainer(overrides: [
      preferencesProvider.overrideWithValue(prefs),
      secretStoreProvider.overrideWithValue(secrets),
    ]);
    addTearDown(c.dispose);
    final old = await c.read(assistantConfigProvider.future);
    expect((old.provider, old.llm.apiKey, old.llm.model), (LlmProvider.deepseek, 'sk-deep', 'deepseek-v4-pro'));
    final notifier = c.read(assistantConfigProvider.notifier);
    expect(await notifier.lastFor(LlmProvider.qwen), isNull);
    await notifier.save(old);
    await notifier.save(AssistantConfig(
      provider: LlmProvider.qwen,
      llm: LlmConfig(baseUrl: LlmProvider.qwen.baseUrl, apiKey: 'sk-qwen', model: 'qwen-x', provider: 'qwen'),
    ));
    expect(await notifier.lastFor(LlmProvider.deepseek),
        (baseUrl: 'https://api.deepseek.com', apiKey: 'sk-deep', model: 'deepseek-v4-pro'));
    expect(prefs.values.values.join(), isNot(contains('sk-')));

    final voice = c.read(voiceConfigProvider.notifier);
    await c.read(voiceConfigProvider.future);
    await voice.save(const VoiceConfig(service: VoiceService.qwen, baseUrl: 'https://v.example', apiKey: 'sk-voice', model: 'm'));
    await voice.save(sameAsChat);
    expect(await voice.lastFor(VoiceService.qwen), (baseUrl: 'https://v.example', apiKey: 'sk-voice', model: 'm'));
    expect(await voice.lastFor(VoiceService.same), isNull);
  });

  testWidgets('换服务商：Key 不带过去，换回来是原来填的', (tester) async {
    await show(tester, const ModelSettingsPage());
    expect((text(tester, 0), text(tester, 1)), ('https://api.deepseek.com', 'sk-deep'));
    await tester.tap(find.text('通义千问').first);
    await frames(tester);
    expect(text(tester, 1), isEmpty);
    await tester.tap(find.text('DeepSeek').first);
    await frames(tester);
    expect((text(tester, 0), text(tester, 1)), ('https://api.deepseek.com', 'sk-deep'));
    expect(find.text('deepseek-v4-pro'), findsOneWidget);
  });

  testWidgets('填齐了自动测一次，改回测过的不再测', (tester) async {
    final model = ScriptedModel([
      for (var i = 0; i < 8; i++) [calls([('t$i', 'ping', {})])],
    ]);
    await show(tester, const ModelSettingsPage(), model: model);
    expect(model.requests, isEmpty, reason: '进来时那组一直在用');
    await tester.tap(find.text('通义千问').first);
    await frames(tester);
    expect(model.requests, isEmpty, reason: '还没填 Key');
    await fill(tester, 1, 'sk-qwen');
    expect(find.textContaining('连接正常，支持工具调用'), findsOneWidget);
    final once = model.requests.length;
    await tester.tap(find.text('DeepSeek').first);
    await frames(tester);
    await tester.tap(find.text('通义千问').first);
    await frames(tester);
    expect(model.requests, hasLength(once));
  });

  testWidgets('Key 被拒：填完就写在原处，不再去测', (tester) async {
    final model = ScriptedModel([]);
    await show(
      tester,
      const ModelSettingsPage(),
      model: model,
      models: (config) async => config.apiKey == 'sk-deep' ? ['deepseek-v4-pro'] : throw const LlmError('invalid key', status: 401),
    );
    await fill(tester, 1, 'sk-wrong');
    expect(find.textContaining('API Key'), findsWidgets);
    expect(find.textContaining('连接失败'), findsOneWidget);
    expect(model.requests, isEmpty);
  });

  testWidgets('外部工具：地址填好就连一次；只填了名称就离开，能接着填', (tester) async {
    final tried = <String>[];
    final c = await show(tester, const McpServerPage(), connect: (server) async {
      tried.add(server.url);
      throw const McpFailure('无法连接，请检查地址与网络');
    });
    await fill(tester, 0, '天气');
    expect(tried, isEmpty);
    await tester.binding.handlePopRoute();
    await frames(tester, 15);
    expect(find.text('已保留填写的内容'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await frames(tester);
    expect(text(tester, 0), '天气');
    await fill(tester, 1, 'mcp.example.com/mcp');
    expect(tried, ['https://mcp.example.com/mcp']);
    expect(find.textContaining('无法连接，请检查地址与网络'), findsOneWidget);
    expect(text(tester, 1), 'https://mcp.example.com/mcp');
    expect((await c.read(mcpServersProvider.future)).single.name, '天气');
  });
}
