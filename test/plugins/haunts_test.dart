// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/haunts_test.dart
//
// 换掉 Remi 的一件工具：示例应用「常去的地方」（miniapps/examples/haunts）代替保存常用地点的工具，另给一份做法说明，
// 在回答里画自己的卡片。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/capabilities/general/files.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/assistant/view_components.dart';

import '../agent/fake_data.dart';
import '../agent/scripted_model.dart';
import '../miniapp/example_apps.dart';
import '../support/reminders.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async =>
      const AssistantConfig(provider: LlmProvider.deepseek, llm: LlmConfig(baseUrl: 'https://example.com/v1', apiKey: 'k', model: 'm'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late ProviderContainer container;
  late ScriptedModel model;
  final storage = MemoryPluginStorage();
  List<ChatDelta> says(String text) => [TextDelta(text), done];


  setUp(() async {
    dir = await Directory.systemTemp.createTemp('haunts');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    UserApps.installed = const [];
    await allowExamples();
    model = ScriptedModel([]);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        chatStoreProvider.overrideWithValue(MemoryChatStore()),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        pluginStorageProvider.overrideWithValue(storage),
      ],
    );
  });

  tearDown(() async {
    UserApps.installed = const [];
    await PluginSwitches.set(hauntsApp.caller, true);
    MiniAppHookCalls.drop(hauntsApp.caller);
    container.dispose();
    MiniAppHosts.stopAll();
    await pumpEventQueue();
    await dir.delete(recursive: true);
  });

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(ok(), isTrue, reason: '等了 5 秒还没变');
  }

  final l10n = lookupL10n(const Locale('zh'));
  Future<void> say(String text) async {
    container
        .read(assistantChatProvider.notifier)
        .send(text, features: const {}, mainCampus: '中关村', l10n: l10n);
    await pumpEventQueue();
    while (container.read(assistantChatProvider).busy) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await pumpEventQueue();
  }

  /// 最近一次请求里的提示。
  String system() => model.requests.last.first.content;

  test('换掉一件工具：别的照旧，提示里只少它那一行；做法说明进索引，读得到；停用后原来的回来', () async {
    final kernel = container.read(pluginKernelProvider);
    await kernel.ready();
    PluginState? stateOf(String id) => kernel.inspect().where((p) => p.plugin.id == id).firstOrNull?.state;

    model.script.add(says('好'));
    await say('你好');
    final before = system().split('\n');
    final tools = model.toolNames.last;
    expect(before.where((l) => l.contains('place_save')), hasLength(1));

    UserApps.installed = const [hauntsApp];
    UserApps.changes.value++;
    await until(
      () => stateOf('remi.tools.place_save') == PluginState.replaced && stateOf(hauntsApp.caller) == PluginState.running,
    );
    container.read(assistantChatProvider.notifier).reset();
    model.script.addAll([
      [
        calls([
          ('a', 'app_haunts_save', {'name': '实验室', 'where': '信息楼 401', 'note': '周末要刷卡'}),
        ]),
      ],
      [calls([('b', 'find_tools', {'query': 'place_save'})])],
      [calls([('c', 'read', {'path': '/skills/meet-up/SKILL.md'})])],
      says('已保存。\n<group refs="app_1"/>'),
    ]);
    await say('我的实验室在信息楼 401，周末要刷卡');
    final after = system().split('\n');
    expect([for (final l in before) if (!after.contains(l)) l], [before.firstWhere((l) => l.contains('place_save'))]);
    expect([for (final l in after) if (!before.contains(l)) l].single, contains('meet-up：约人见面'));
    expect(model.toolNames.last, unorderedEquals([...tools, 'app_haunts_save']));
    final results = [for (final m in model.requests.last) if (m.role == ChatRole.tool) m.content];
    expect(results[0], allOf(contains('信息楼 401'), contains('<group refs=')));
    expect(results[1], isNot(contains('"name":"place_save"')));
    expect(results[2], contains('先从里面选'));
    // 卡片：数据跟着回答走，记进对话记录、读回来还是它。
    final reply = container.read(assistantChatProvider).turns.last as ReplyTurn;
    final card = reply.items.values.whereType<PluginCardItem>().single;
    expect((card.plugin, card.title), ('app:haunts', '常去的地方'));
    final back = ViewItem.fromJson(card.toJson().cast(), image: (_) => null)! as PluginCardItem;
    expect(back.toJson(), card.toJson());

    await PluginSwitches.set(hauntsApp.caller, false);
    await until(() => stateOf('remi.tools.place_save') == PluginState.running);
    container.read(assistantChatProvider.notifier).reset();
    model.script.add(says('好'));
    await say('你好');
    expect(system().split('\n'), before);
    expect(model.toolNames.last, tools);
  });

  testWidgets('回答里的卡片由应用画，停用后只剩标题和一句说明', (tester) async {
    UserApps.installed = const [hauntsApp];
    late final Kernel kernel;
    await tester.runAsync(() async {
      kernel = container.read(pluginKernelProvider);
      await until(() => kernel.inspect().any((p) => p.plugin.id == hauntsApp.caller && p.state == PluginState.running));
    });
    const part = ComponentPart(
      layout: ViewLayout.group,
      title: null,
      items: [
        PluginCardItem(
          plugin: 'app:haunts',
          point: 'remi.card:0',
          title: '常去的地方',
          data: {'name': '实验室', 'where': '信息楼 401', 'note': '周末要刷卡'},
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: rucTheme(Brightness.light),
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: PluginHost(kernel: kernel, child: const Scaffold(body: ViewComponent(part: part))),
        ),
      ),
    );
    for (var i = 0; i < 100 && find.text('实验室').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('常去的地方'), findsOneWidget);
    expect(find.text('实验室'), findsOneWidget);
    expect(find.text('信息楼 401，周末要刷卡'), findsOneWidget);

    await tester.runAsync(() async {
      await PluginSwitches.set(hauntsApp.caller, false);
      await until(() => !kernel.isInstalled(hauntsApp.caller));
    });
    await tester.pumpAndSettle();
    expect(find.text('常去的地方'), findsOneWidget);
    expect(find.text('实验室'), findsNothing);
    expect(find.text('应用已停用或删除，无法显示'), findsOneWidget);
  });
}
