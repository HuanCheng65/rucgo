/// 上下文预算：估算、切分、压缩的时机与超长时的重试。
library;

import 'package:flutter/widgets.dart' show Locale;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/context_budget.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/systems/portal/identity.dart';

import 'fake_data.dart';
import '../support/reminders.dart';
import 'package:rucgo/state/dependencies.dart';

/// 按剧本回话：每一段要么是几块增量，要么是一个要抛的错。每次请求的消息与工具都记下。
class _Model implements ChatModel {
  _Model(this.script);

  final List<Object> script;
  final requests = <List<ChatMessage>>[];
  final tools = <List<ToolSpec>>[];

  final choices = <Object?>[];

  /// 摘要请求（末尾是 [summaryPrompt] 的那几次）。
  List<List<ChatMessage>> get summaries => [
        for (final r in requests)
          if (r.last.content.endsWith(summaryPrompt.trim())) r,
      ];

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools, {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    requests.add([...messages]);
    this.tools.add(tools);
    choices.add(toolChoice);
    final turn = script[requests.length - 1];
    if (turn is Exception) throw turn;
    yield* Stream.fromIterable(turn as List<ChatDelta>);
  }
}

List<ChatDelta> _say(String text, {int? used}) => [
      TextDelta(text),
      TurnEnd(
        toolCalls: const [],
        finishReason: 'stop',
        usage: used == null ? null : TokenUsage(promptTokens: used - 10, completionTokens: 10),
      ),
    ];

/// 一段约 [n] 个 token 的中文。
String _long(int n) => '长' * n;

const _overflow = LlmError("This model's maximum context length is 65536 tokens.", status: 400);

/// 预设表里没有的模型：窗口要查 /models，查不到按默认 64k。
class _Fixed extends AssistantConfigNotifier {
  _Fixed([this.model = 'some-model']);

  final String model;

  @override
  Future<AssistantConfig> build() async => AssistantConfig(
        provider: LlmProvider.custom,
        llm: LlmConfig(baseUrl: 'https://api.example.com/v1', apiKey: 'sk-test', model: model),
      );
}

void main() {
  group('估算', () {
    test('汉字与中文标点 1 字 1 个，其余 4 个字符 1 个', () {
      expect(estimateTokens(''), 0);
      expect(estimateTokens('你好，世界。'), 6);
      expect(estimateTokens('abcd'), 1);
      expect(estimateTokens('abcde'), 2);
      expect(estimateTokens('明天 14:00'), 2 + 2);
    });

    test('量过的前缀用服务端的数，后面的按字数估；没量过整个估，系统提示与工具定义也算', () {
      const system = ChatMessage.system('系统');
      const tool = ToolSpec(name: 'f', description: '查', parameters: {});
      final history = [const ChatMessage.user('问'), const ChatMessage.assistant('答')];
      const next = [ChatMessage.user('再问')];
      final measured = estimateHistory(
        history: history,
        next: next,
        measured: const MeasuredPrefix(tokens: 1000, messages: 2),
        system: system,
        tools: const [tool],
        withReasoning: false,
      );
      expect(measured, 1000 + estimateMessages(next, withReasoning: false));
      final rough = estimateHistory(
        history: history,
        next: next,
        measured: null,
        system: system,
        tools: const [tool],
        withReasoning: false,
      );
      expect(rough, estimateRequest([system, ...history, ...next], const [tool], withReasoning: false));
      expect(rough, greaterThan(estimateMessages([...history, ...next], withReasoning: false)));
    });

    test('推理过程只在要发回去时算', () {
      const m = [ChatMessage.assistant('答', reasoning: '想了很久很久')];
      expect(estimateMessages(m, withReasoning: true), greaterThan(estimateMessages(m, withReasoning: false)));
    });

    test('预设模型的窗口：整个名字对上才算，快照只认文档说同一型号的', () {
      expect(presetWindow('gpt-5.4-mini'), 272000);
      expect(presetWindow('gpt-5.4-mini-2026-03-17'), 272000);
      expect(presetWindow('gpt-5.4'), isNull);
      expect(presetWindow('deepseek-flash'), 1000000);
      expect(presetWindow('deepseek-v4-flash'), 1000000);
      expect(presetWindow('deepseek-v4-pro'), 1000000);
      expect(presetWindow(' DeepSeek-Flash '), 1000000);
      expect(presetWindow('qwen-plus'), 995904);
      // 旧快照窗口小得多，不按前缀算。
      expect(presetWindow('qwen-plus-2025-01-25'), isNull);
      expect(presetWindow('qwen-max'), isNull);
    });

    test('阈值是窗口的 70%', () {
      expect(overBudget(44800, defaultContextWindow), false);
      expect(overBudget(44801, defaultContextWindow), true);
    });
  });

  group('压完腾得出空间', () {
    test('留下的加摘要不超过可用空间的一半', () {
      // 可用空间 100000×0.7−10000=60000，一半 30000，摘要留 2000。
      expect(roomAfter(window: 100000, fixed: 10000, kept: 28000), true);
      expect(roomAfter(window: 100000, fixed: 10000, kept: 28001), false);
      // 系统提示本身就占满了：压了也没用。
      expect(roomAfter(window: 100000, fixed: 67000, kept: 0), false);
    });
  });

  group('compactHistory', () {
    const system = ChatMessage.system('系统提示');
    const spec = ToolSpec(name: 'card_overview', description: '校园卡', parameters: {'type': 'object'});
    const call = ToolCall(id: 'c1', name: 'card_overview', arguments: '{}');

    test('摘要请求与对话共用前缀：同系统提示、同工具、同历史，末尾加摘要说法，不许调工具；整段换成摘要', () async {
      final model = _Model([_say('目标：约研讨间。')]);
      final history = [
        const ChatMessage.user('q1'),
        const ChatMessage.assistant('', toolCalls: [call]),
        const ChatMessage.tool(callId: 'c1', content: '{}'),
        const ChatMessage.assistant('a1', reasoning: '想'),
        const ChatMessage.user('q2'),
        const ChatMessage.assistant('a2'),
      ];
      final out = (await compactHistory(model,
          system: system, tools: [spec], history: history, cancelled: Completer<void>().future))!;
      final request = model.requests.single;
      expect(request.take(history.length + 1).map((m) => m.toJson()),
          [system, ...history].map((m) => m.toJson()));
      expect(request.last.content, summaryPrompt.trim());
      expect(model.tools.single.single.name, 'card_overview');
      expect(model.choices.single, 'none');
      expect(out, hasLength(1));
      expect(out.single.content, '<conversation_summary>\n目标：约研讨间。\n</conversation_summary>');
    });

    test('一问中途压：这一问的原话原样留下，现状接在摘要后面；停在没结果的调用上的不发那次调用', () async {
      final model = _Model([_say('做到一半')]);
      final history = [
        const ChatMessage.user('q1'),
        const ChatMessage.assistant('a1'),
        const ChatMessage.user('q2'),
        ChatMessage.attached([const TextPart('图')]),
        const ChatMessage.assistant('', toolCalls: [call]),
      ];
      final out = (await compactHistory(model,
          system: system,
          tools: [spec],
          history: history,
          cancelled: Completer<void>().future,
          pending: true,
          appendix: '<current_state>\n步骤\n</current_state>'))!;
      expect(model.requests.single.any((m) => m.toolCalls.isNotEmpty), false);
      expect(out.map((m) => m.role), [ChatRole.user, ChatRole.user]);
      expect(out.first.content, startsWith('<conversation_summary>\n做到一半\n</conversation_summary>\n<current_state>'));
      expect(out.last.content, 'q2');
    });

    test('对话本身发不出去（超长被拒）：改把原文压成文字单独发', () async {
      final model = _Model([_overflow, _say('摘要')]);
      final history = [const ChatMessage.user('q1'), const ChatMessage.assistant('a1')];
      final out = (await compactHistory(model,
          system: system, tools: [spec], history: history, cancelled: Completer<void>().future))!;
      final fallback = model.requests.last;
      expect(fallback.first.content, transcriptSystem);
      expect(fallback.last.content, contains('[用户]\nq1'));
      expect(model.tools.last, isEmpty);
      expect(out.single.content, contains('摘要'));
    });

    test('压第二次：上一次的摘要在历史开头，一起交给模型并入', () async {
      final model = _Model([_say('新摘要')]);
      final history = [
        const ChatMessage.user('<conversation_summary>\n已约下 sp_3。\n</conversation_summary>'),
        const ChatMessage.user('q2'),
        const ChatMessage.assistant('a2'),
      ];
      final out = (await compactHistory(model,
          system: system, tools: [spec], history: history, cancelled: Completer<void>().future))!;
      expect(model.requests.single[1].content, contains('已约下 sp_3。'));
      expect(out.single.content, '<conversation_summary>\n新摘要\n</conversation_summary>');
      expect(summaryPrompt, contains('<conversation_summary>'));
    });

    test('模型没给摘要：报错，不用空摘要顶替', () async {
      final model = _Model([_say('')]);
      final history = [
        for (final q in ['q1', 'q2', 'q3']) ...[ChatMessage.user(q), ChatMessage.assistant('a')],
      ];
      await expectLater(
          compactHistory(model, system: system, tools: [spec], history: history, cancelled: Completer<void>().future),
          throwsA(isA<LlmError>()));
    });

    test('工具结果太长的只留开头', () {
      final text = renderTranscript([ChatMessage.tool(callId: 'c', content: 'x' * 5000)]);
      expect(text.length, lessThan(2200));
      expect(text, contains('（后略）'));
    });
  });

  group('对话', () {
    late ProviderContainer container;
    late _Model model;
    var windowAsked = 0;

    ProviderContainer make(_Model m, {int? window, String name = 'some-model'}) {
      model = m;
      windowAsked = 0;
      final c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          assistantConfigProvider.overrideWith(() => _Fixed(name)),
          chatModelFactoryProvider.overrideWithValue((_) => m),
          contextWindowProvider.overrideWithValue((_) async {
            windowAsked++;
            return window;
          }),
          siteDirectoryProvider.overrideWith((ref) async => testDirectory),
          assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
          assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
          chatStoreProvider.overrideWithValue(MemoryChatStore()),
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          authLogProvider.overrideWithValue(MemoryAuthLog()),
          hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          authSettingsProvider.overrideWith(FixedAuthSettings.new),
          checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<void> say(String text) async {
      container.read(assistantChatProvider.notifier).send(text, features: const {}, mainCampus: '中关村', l10n: lookupL10n(const Locale('zh')));
      await Future<void>.delayed(Duration.zero);
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    List<ChatMessage> history() => container.read(assistantChatProvider).history;
    ReplyTurn last() => container.read(assistantChatProvider).turns.last as ReplyTurn;

    test('没超阈值：不压，也不去取模型清单', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _say('a4')]));
      for (final q in ['q1', 'q2', 'q3', 'q4']) {
        await say(q);
      }
      expect(model.summaries, isEmpty);
      expect(windowAsked, 0);
      expect(history(), hasLength(8));
    });

    test('按字数估超了阈值：新一问之前整段压成摘要；这一问照常问', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _say('摘要一'), _say('a4')]));
      for (final q in [_long(16000), _long(16000), _long(16000)]) {
        await say(q);
      }
      expect(model.summaries, isEmpty);
      await say('q4');
      expect(model.summaries, hasLength(1));
      expect(windowAsked, 1);
      final sent = model.requests.last;
      expect(sent.first.content, systemPrompt(memory: true));
      final rest = sent.skip(1).toList();
      // 摘要与这一问发出去并成一条。
      expect(rest.single.content, startsWith('<conversation_summary>\n摘要一\n</conversation_summary>\n<context>'));
      expect(rest.single.content, contains('q4'));
      expect(last().text, 'a4');
      expect(last().status, ReplyStatus.done);
      // 界面上的四问都还在。
      expect(container.read(assistantChatProvider).turns, hasLength(8));
    });

    test('模型清单写了更大的窗口：按它算，不压', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _say('a4'), _say('a5')]), window: 200000);
      for (final q in [_long(16000), _long(16000), _long(16000), 'q4', 'q5']) {
        await say(q);
      }
      expect(model.summaries, isEmpty);
      // 窗口只取一次。
      expect(windowAsked, 1);
    });

    test('预设表里有的模型：按表里的窗口算，不去取模型清单，48k 不压', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _say('a4')]), name: 'deepseek-flash');
      for (final q in [_long(16000), _long(16000), _long(16000), 'q4']) {
        await say(q);
      }
      expect(model.summaries, isEmpty);
      expect(windowAsked, 0);
    });

    test('服务端报的用量超了阈值：即使字很少也压', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3', used: 50000), _say('摘要'), _say('a4')]));
      for (final q in ['q1', 'q2', 'q3', 'q4']) {
        await say(q);
      }
      expect(model.summaries, hasLength(1));
      expect(model.requests.last.skip(1).first.content, startsWith('<conversation_summary>\n摘要\n'));
    });

    test('历史停在一个还没答的追问上：回答时不压，下一问才压', () async {
      container = make(_Model([
        _say('a1'),
        _say('a2'),
        [
          TurnEnd(
            toolCalls: [
              ToolCall(id: 'ask1', name: 'ask_user', arguments: jsonEncode({'question': '哪天？', 'options': ['今天', '明天']})),
            ],
            finishReason: 'tool_calls',
            usage: const TokenUsage(promptTokens: 49990, completionTokens: 10),
          ),
        ],
        _say('好的'),
        _say('摘要'),
        _say('a5'),
      ]));
      for (final q in ['q1', 'q2', 'q3']) {
        await say(q);
      }
      expect(last().ask, isNotNull);
      await say('今天');
      expect(model.summaries, isEmpty);
      expect(last().text, '好的');
      // 回答作为那次调用的结果发回，紧跟在调用后面。
      expect(model.requests.last.last.toolCallId, 'ask1');
      await say('q5');
      expect(model.summaries, hasLength(1));
      expect(last().text, 'a5');
    });

    test('一问进行中因超长被拒：压缩一次后重发这一轮', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _overflow, _say('摘要'), _say('a4')]));
      for (final q in ['q1', 'q2', 'q3', 'q4']) {
        await say(q);
      }
      expect(model.summaries, hasLength(1));
      expect(last().status, ReplyStatus.done);
      expect(last().text, 'a4');
      // 重发的那一轮：摘要后面跟着正在问的 q4 原话，较早的 q3 只在摘要里。
      final resent = model.requests.last.skip(1).toList();
      expect(resent.first.content, startsWith('<conversation_summary>\n摘要\n'));
      expect(resent.first.content, isNot(contains('q3')));
      expect(resent.first.content, contains('q4'));
      expect(history().first.content, startsWith('<conversation_summary>\n摘要\n'));
      expect(history().last.content, 'a4');
    });

    test('压缩后重发仍超长：不再重试，照常报错', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _overflow, _say('摘要'), _overflow]));
      for (final q in ['q1', 'q2', 'q3', 'q4']) {
        await say(q);
      }
      expect(model.summaries, hasLength(1));
      expect(model.requests, hasLength(6));
      expect(last().status, ReplyStatus.failed);
      expect(last().error, isA<LlmError>());
    });

    test('别的错误不压缩', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), const LlmError('Insufficient Balance', status: 402)]));
      for (final q in ['q1', 'q2', 'q3', 'q4']) {
        await say(q);
      }
      expect(model.summaries, isEmpty);
      expect(last().status, ReplyStatus.failed);
    });

    test('前缀缓存：压缩后的新历史定下来，下一问原样排在开头', () async {
      container = make(_Model([_say('a1'), _say('a2'), _say('a3'), _say('摘要'), _say('a4'), _say('a5')]));
      // 留下的两问加上工具定义（站点目录简版占了一大块）不能再超阈值，否则 q5 之前又压一次。
      for (final q in [_long(12000), _long(12000), _long(12000), 'q4']) {
        await say(q);
      }
      final before = model.requests.last;
      await say('q5');
      final after = model.requests.last;
      expect(model.summaries, hasLength(1));
      String encode(ChatMessage m) => jsonEncode(m.toJson(withReasoning: true));
      expect(after.take(before.length).map(encode).toList(), before.map(encode).toList());
    });

    test('换新对话：量过的用量作废', () async {
      container = make(_Model([_say('a1', used: 50000), _say('b1'), _say('b2'), _say('b3')]));
      await say('q1');
      container.read(assistantChatProvider.notifier).reset();
      for (final q in ['b1', 'b2', 'b3']) {
        await say(q);
      }
      expect(model.summaries, isEmpty);
    });
  });
}
