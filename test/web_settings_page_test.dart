import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/web_access.dart';
import 'package:rucgo/ui/assistant/web_settings_page.dart';
import 'package:rucgo/ui/settings/settings_widgets.dart';
import 'package:rucgo/web/engine.dart';
import 'package:rucgo/web/search.dart';

import 'support/reminders.dart' show MemoryPrefs;
import 'voice/fake_voice.dart' show MemorySecrets;

class _Config extends AssistantConfigNotifier {
  _Config(this.provider);

  final LlmProvider provider;

  @override
  Future<AssistantConfig> build() async => AssistantConfig(
        provider: provider,
        llm: LlmConfig(baseUrl: provider.baseUrl, apiKey: 'sk-model', model: 'm', provider: provider.id),
      );
}

void main() {
  late MemorySecrets secrets;
  final shot = GlobalKey();

  Future<ProviderContainer> open(
    WidgetTester tester, {
    LlmProvider provider = LlmProvider.deepseek,
    WebSearcher? searcher,
  }) async {
    tester.view
      ..physicalSize = const Size(780, 2200)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    secrets = MemorySecrets();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        secretStoreProvider.overrideWithValue(secrets),
        assistantConfigProvider.overrideWith(() => _Config(provider)),
        if (searcher != null) webSearcherProvider.overrideWithValue(searcher),
      ],
      child: RepaintBoundary(
        key: shot,
        child: MaterialApp(
          theme: rucTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const WebSettingsPage(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(WebSettingsPage)));
  }

  /// SHOTS=目录 时存一张图。
  Future<void> save(WidgetTester tester, String name) async {
    final dir = Platform.environment['SHOTS'];
    if (dir == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ImageByteFormat.png);
      File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Finder row(String title) => find.widgetWithText(SettingsSwitchTile, title);
  bool on(WidgetTester tester, String title) => tester.widget<SettingsSwitchTile>(row(title)).value;

  setUpAll(() async {
    final font = Platform.environment['SHOT_FONT'];
    if (font == null) return;
    final bytes = File(font).readAsBytesSync().buffer.asByteData();
    for (final family in ['Roboto', 'Manrope']) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
  });

  testWidgets('默认开着、用搜索引擎；每组至少留一项', (tester) async {
    final container = await open(tester);
    await save(tester, 'engines');
    for (final name in ['允许联网', '必应', '百度', '搜狗', 'Google', '360 搜索', '百度学术', 'OpenAlex', 'arXiv']) {
      expect(on(tester, name), isTrue, reason: name);
    }
    for (final name in ['必应', '百度', '搜狗', 'Google']) {
      await tester.tap(row(name));
      await tester.pumpAndSettle();
    }
    expect(tester.widget<SettingsSwitchTile>(row('360 搜索')).onChanged, isNull);
    expect([for (final e in container.read(webSearcherProvider).engines) e.name], ['360 搜索']);

    await tester.tap(row('OpenAlex'));
    await tester.pumpAndSettle();
    expect(find.text('OpenAlex API Key'), findsNothing);
    final access = (await container.read(webAccessProvider.future))!;
    expect([for (final s in access.papers.sources) s.name], ['百度学术', 'arXiv']);
    expect(access.hosted, isNull);
  });

  testWidgets('关闭以后收起其余设置，工具拿不到联网', (tester) async {
    final container = await open(tester);
    await tester.tap(row('允许联网'));
    await tester.pumpAndSettle();
    expect(find.text('搜索方式'), findsNothing);
    expect(await container.read(webAccessProvider.future), isNull);
  });

  testWidgets('改用 DeepSeek：模型也是它时用同一个 Key', (tester) async {
    final container = await open(tester);
    await tester.tap(find.widgetWithText(SettingsChoiceTile, 'DeepSeek'));
    await tester.pumpAndSettle();
    await save(tester, 'deepseek');
    expect(find.text('与模型相同'), findsOneWidget);
    expect(find.text('使用的搜索引擎'), findsNothing);
    expect((await container.read(webAccessProvider.future))!.hosted, isNotNull);
  });

  testWidgets('改用 DeepSeek：模型是别家时单独填 Key', (tester) async {
    await open(tester, provider: LlmProvider.qwen);
    await tester.tap(find.widgetWithText(SettingsChoiceTile, 'DeepSeek'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'sk-own');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(await secrets.read(WebKeys.deepseekKey), 'sk-own');
  });

  testWidgets('搜索引擎要求验证时给出入口，恢复后收起', (tester) async {
    final searcher = WebSearcher(engines: searchEngines, open: (url, {until}) async => (url: url, html: ''));
    await open(tester, searcher: searcher);
    expect(find.text('前往验证'), findsNothing);
    searcher.blocked.value = <WebEngine, Uri>{searchEngines[1]: Uri.parse('https://www.baidu.com/s?wd=a')};
    await tester.pumpAndSettle();
    await save(tester, 'blocked');
    expect(find.text('百度需要验证'), findsOneWidget);
    searcher.blocked.value = const {};
    await tester.pumpAndSettle();
    expect(find.text('前往验证'), findsNothing);
  });

  testWidgets('只剩一项时写明为什么关不掉', (tester) async {
    final c = await open(tester);
    expect(find.text('至少保留 1 项'), findsNothing);
    for (final e in searchEngines.skip(1)) {
      await c.read(webSettingsProvider.notifier).toggle(e.id, false);
    }
    await tester.pumpAndSettle();
    expect(find.text('至少保留 1 项'), findsOneWidget);
  });
}
