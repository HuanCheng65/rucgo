import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/memory_tools.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/assistant/assistant_settings_page.dart';

import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';
import '../support/reminders.dart';
import 'package:rucgo/state/dependencies.dart';

Map<String, dynamic> _json(ToolRun run) => jsonDecode(run.content) as Map<String, dynamic>;

class _Fixed extends AssistantConfigNotifier {
  _Fixed(this.initial);

  final AssistantConfig initial;
  AssistantConfig? saved;

  @override
  Future<AssistantConfig> build() async => initial;

  @override
  Future<void> save(AssistantConfig config) async {
    saved = config;
    state = AsyncData(config);
  }
}

AssistantConfig _config({bool memory = true}) => AssistantConfig(
      provider: LlmProvider.deepseek,
      memory: memory,
      llm: const LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
    );

void main() {
  group('记忆工具', () {
    ToolBox box(MemoryStore memory, ChatStore log) => ToolBox(
          const [MemorySaveTool(), MemorySearchTool(), MemoryDeleteTool(), ConversationSearchTool()],
          context: ToolContext(data: FakeData(), refs: RefTable(), now: testNow, memory: memory, conversations: log),
        );
    ToolCall call(String name, Map<String, Object?> args) => ToolCall(id: 'c', name: name, arguments: jsonEncode(args));

    test('记下、改写、按关键词查、删掉；编号对不上时报给模型', () async {
      final memory = InMemoryMemoryStore();
      final tools = box(memory, MemoryChatStore());
      expect(_json(await tools.run(call('memory_save', {'text': '自习喜欢图书馆三层'})))['saved'], 'mem_1');
      await tools.run(call('memory_save', {'text': '约研讨间常和 2023000001 一起'}));
      await tools.run(call('memory_save', {'id': 'mem_1', 'text': '自习喜欢图书馆四层'}));
      final found = _json(await tools.run(call('memory_search', {'query': '图书馆 四层'})));
      expect([for (final m in found['memories'] as List) m['id']], ['mem_1']);
      expect((await tools.run(call('memory_save', {'id': 'mem_9', 'text': 'x'}))).failure, contains('没有编号为 mem_9'));
      await tools.run(call('memory_delete', {'id': 'mem_1'}));
      expect([for (final e in await memory.all()) e.id], ['mem_2']);
      // 删掉的号不再发：新记的一条是 mem_3。
      expect(_json(await tools.run(call('memory_save', {'text': '晚上不约'})))['saved'], 'mem_3');
    });

    test('翻以前的对话：每个词都出现在同一问一答里才算', () async {
      ChatTurnEntry turn(DateTime at, String q, String a) =>
          ChatTurnEntry(at, question: q, answer: a, steps: const [], cards: const [], status: ChatTurnStatus.done);
      final log = MemoryChatStore();
      await log.append('a', turn(DateTime(2026, 11, 20, 9), '约 B301', '已约好 B301 14:00'));
      await log.append('b', turn(DateTime(2026, 11, 21, 9), '余额', '¥86.40'));
      final out = _json(await box(InMemoryMemoryStore(), log).run(call('conversation_search', {'query': 'B301 14:00'})));
      expect([for (final e in out['exchanges'] as List) e['user']], ['约 B301']);
    });
  });

  test('「关于你」索引：一条一行，超过条数或字数的只说还有几条', () {
    final now = DateTime(2026, 11, 30);
    final many = [for (var i = 1; i <= 40; i++) MemoryEntry(id: 'mem_$i', text: '第 $i 条', updated: now)];
    final index = memoryIndex(many)!;
    expect(index.split('\n').first, '- mem_1：第 1 条');
    expect(index.split('\n').length, memoryIndexEntries + 1);
    expect(index, endsWith('- 另有 10 条，用 memory_search 查'));
    final long = [for (var i = 1; i <= 30; i++) MemoryEntry(id: 'mem_$i', text: '很' * 100, updated: now)];
    expect(memoryIndex(long)!.length, lessThanOrEqualTo(memoryIndexChars + 40));
    expect(memoryIndex(const []), isNull);
  });

  test('存在本机文件里：一条一个文件，重开还在，删光以后编号也不重来', () async {
    final dir = await Directory.systemTemp.createTemp('memory');
    addTearDown(() => dir.delete(recursive: true));
    final store = FileMemoryStore(Directory('${dir.path}/memory'));
    await store.save(text: '甲', now: DateTime(2026, 11, 30, 9));
    await store.save(text: '乙', now: DateTime(2026, 11, 30, 10));
    expect([for (final e in await FileMemoryStore(Directory('${dir.path}/memory')).all()) e.text], ['乙', '甲']);
    await store.delete('mem_1');
    await store.delete('mem_2');
    expect((await store.save(text: '丙', now: DateTime(2026, 11, 30, 11))).id, 'mem_3');
  });

  group('对话里的记忆', () {
    Future<(ScriptedModel, ProviderContainer)> ask(AssistantConfig config, MemoryStore memory, ChatStore log) async {
      final model = ScriptedModel([
        [calls([('m1', 'memory_save', {'text': '自习喜欢图书馆三层'})])],
        [const TextDelta('记住了。'), done],
      ]);
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          assistantConfigProvider.overrideWith(() => _Fixed(config)),
          chatModelFactoryProvider.overrideWithValue((_) => model),
          siteDirectoryProvider.overrideWith((ref) async => testDirectory),
          assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
          assistantMemoryProvider.overrideWithValue(memory),
          chatStoreProvider.overrideWithValue(log),
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          authLogProvider.overrideWithValue(MemoryAuthLog()),
          hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          authSettingsProvider.overrideWith(FixedAuthSettings.new),
          checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        ],
      );
      container.read(assistantChatProvider.notifier).send('记住我自习喜欢图书馆三层', features: const {}, mainCampus: '中关村', l10n: lookupL10n(const Locale('zh')));
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return (model, container);
    }

    test('开着：带索引、给记忆工具与对话检索', () async {
      final memory = InMemoryMemoryStore();
      await memory.save(text: '联系电话 13800000000', now: DateTime(2026, 11, 1));
      final log = MemoryChatStore();
      final (model, container) = await ask(_config(), memory, log);
      addTearDown(container.dispose);
      expect(model.requests.first.first.content, systemPrompt(memory: true));
      expect(model.requests.first.last.content, contains('<memory>\n- mem_1：联系电话 13800000000\n</memory>'));
      expect([for (final e in await memory.all()) e.text], contains('自习喜欢图书馆三层'));
      expect(model.toolNames.first, contains('conversation_search'));
      expect((await log.all()).single.title, '记住我自习喜欢图书馆三层');
    });

    test('关着：不带索引、不给记忆工具与对话检索；对话记录照存（与记忆分开）', () async {
      final memory = InMemoryMemoryStore();
      final log = MemoryChatStore();
      final (model, container) = await ask(_config(memory: false), memory, log);
      addTearDown(container.dispose);
      expect(model.requests.first.first.content, systemPrompt(memory: false));
      expect(model.requests.first.last.content, isNot(contains('<memory>')));
      // 模型照样调了 memory_save，可工具清单里没有它：报回去，什么也没记。
      expect(model.requests[1].last.content, contains('没有名为 memory_save 的工具'));
      expect(await memory.all(), isEmpty);
      expect(model.toolNames.first, isNot(contains('conversation_search')));
      expect(await log.all(), hasLength(1));
    });
  });

  testWidgets('设置页：「思考」与「授权」之间有「记忆」组；开关存下，点开列出记住的内容，能删', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final memory = InMemoryMemoryStore();
    await memory.save(text: '自习喜欢图书馆三层', now: DateTime(2026, 11, 30));
    final notifier = _Fixed(_config());
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(() => notifier),
        voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
        assistantMemoryProvider.overrideWithValue(memory),
        chatStoreProvider.overrideWithValue(MemoryChatStore()),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        modelListProvider.overrideWithValue((_) async => throw const LlmError('offline')),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        // 「记忆」一组是记忆插件放进来的，要有内核。
        builder: (context, child) => Consumer(
          builder: (context, ref, _) => PluginHost(kernel: ref.watch(pluginKernelProvider), child: child!),
        ),
        home: const AssistantSettingsPage(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final ys = [for (final t in ['思考', '记忆', '授权']) tester.getTopLeft(find.text(t).first).dy];
    expect(ys, orderedEquals([...ys]..sort()));
    expect(find.text('对话里提到的偏好和习惯会被记住，下次直接用。课表、预约这类随时查得到的不记。只保存在本机。'), findsOneWidget);
    expect(find.text('记住的内容 · 1 条'), findsOneWidget);

    await tester.tap(find.text('使用记忆'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(notifier.saved?.memory, isFalse);

    await tester.tap(find.text('记住的内容 · 1 条'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('自习喜欢图书馆三层'), findsOneWidget);
    expect(find.text('助手会参考这些内容，但每次办事前仍以学校系统里的实时数据为准。'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(await memory.all(), isEmpty);
    expect(find.text('还没有记住任何内容。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
