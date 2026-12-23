// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/notebook_test.dart
//
// 整个换掉一个自带插件：示例应用「主题记忆」（miniapps/examples/notebook）代替 Remi 自带的记忆，存成
// 按主题的文档。换上时自带的工具、提示、对话开头的内容与设置里那一组都没有了，Remi 用新的这套照常
// 记、照常读；停用应用，自带的带着原来的内容回来，应用写的文档也还在。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/capabilities/general/files.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import 'package:rucgo/plugins/points.dart' show remiSettings;
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';

import '../agent/fake_data.dart';
import '../agent/scripted_model.dart';
import '../miniapp/example_apps.dart';
import '../support/reminders.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async =>
      const AssistantConfig(provider: LlmProvider.deepseek, llm: LlmConfig(baseUrl: 'https://example.com/v1', apiKey: 'k', model: 'm'));
}

const _own = ['memory_save', 'memory_search', 'memory_delete', 'conversation_search'];
const _app = ['app_notebook_past', 'app_notebook_read', 'app_notebook_write'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late ProviderContainer container;
  late ScriptedModel model;
  final storage = MemoryPluginStorage();
  List<ChatDelta> says(String text) => [TextDelta(text), done];


  setUp(() async {
    dir = await Directory.systemTemp.createTemp('notebook');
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
    await PluginSwitches.set(notebookApp.caller, true);
    MiniAppHookCalls.drop(notebookApp.caller);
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

  /// 最近一次请求里的提示与用户那条。
  String system() => model.requests.last.first.content;
  String asked() => model.requests.last.lastWhere((m) => m.role == ChatRole.user).content;

  test('换上另一套记忆，Remi 照常记、照常读；停用后原来的带着内容回来', () async {
    final kernel = container.read(pluginKernelProvider);
    await kernel.ready();
    PluginState? stateOf(String id) =>
        kernel.inspect().where((p) => p.plugin.id == id).firstOrNull?.state;
    List<String> settings() => [for (final (plugin, _) in kernel.wrappers(remiSettings.name)) plugin.id];

    // 原来的：记下一件事。
    model.script.addAll([[calls([('a', 'memory_save', {'text': '常去图书馆三层自习'})])], says('记住了')]);
    await say('我常去图书馆三层自习');
    expect(model.toolNames.last, containsAll(_own));
    expect(settings(), ['remi.memory']);

    // 换上：自带的一样都不剩，新的三个动作一直在工具里。
    UserApps.installed = const [notebookApp];
    UserApps.changes.value++;
    await until(() => stateOf('remi.memory') == PluginState.replaced && stateOf(notebookApp.caller) == PluginState.running);
    container.read(assistantChatProvider.notifier).reset();
    model.script.addAll([
      [calls([('b', 'app_notebook_write', {'topic': '饮食', 'summary': '不吃辣', 'content': '# 饮食\n不吃辣，对花生过敏。'})])],
      says('写好了'),
    ]);
    await say('我不吃辣，对花生过敏');
    expect(model.toolNames.last, containsAll(_app));
    expect(model.toolNames.last.where(_own.contains), isEmpty);
    expect(system(), contains('<topics_use>'));
    expect(system(), isNot(contains('<memory')));
    expect(asked(), contains('<topics>'));
    expect(asked(), isNot(contains('<memory>')));
    expect(settings(), [notebookApp.caller]);

    // 新的一段对话：开头有这个主题，读得到全文，也找得到以前的对话。
    container.read(assistantChatProvider.notifier).reset();
    model.script.addAll([
      [calls([('c', 'app_notebook_read', {'topic': '饮食'})])],
      [calls([('d', 'app_notebook_past', {'query': '图书馆 自习'})])],
      says('别点宫保鸡丁'),
    ]);
    await say('中午吃什么');
    expect(asked(), contains('饮食：不吃辣'));
    final results = [for (final m in model.requests.last) if (m.role == ChatRole.tool) m.content];
    expect(results.first, contains('对花生过敏'));
    expect(results.last, contains('我常去图书馆三层自习'));
    // 一直在工具里的，查找时不再列一遍。
    model.script.addAll([[calls([('e', 'find_tools', {'query': '主题'})])], says('好')]);
    await say('有哪些工具');
    expect([for (final m in model.requests.last) if (m.role == ChatRole.tool) m.content].last, isNot(contains('app_notebook_read')));

    // 停用：自带的回来，记下的还在；应用的文档也留着。
    await PluginSwitches.set(notebookApp.caller, false);
    await until(() => stateOf('remi.memory') == PluginState.running);
    container.read(assistantChatProvider.notifier).reset();
    model.script.add(says('图书馆三层'));
    await say('我常去哪自习');
    expect(model.toolNames.last, containsAll(_own));
    expect(model.toolNames.last.where(_app.contains), isEmpty);
    expect(asked(), contains('常去图书馆三层自习'));
    expect(asked(), isNot(contains('<topics>')));
    expect(settings(), ['remi.memory']);
    final kept = await PluginFolders(
      () async => Directory('${dir.path}/capabilities'),
    ).files(notebookApp.caller).read('topics/饮食.md');
    expect(kept, contains('对花生过敏'));
  });
}
