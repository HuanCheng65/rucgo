/// 前缀缓存：系统提示与工具定义逐字节固定，历史只追加不改写。
///
/// 模型服务按请求的前缀缓存。连续两次请求里，前一次发过的每一条消息都要原样出现在
/// 后一次的开头，系统提示与工具定义一个字节都不能变。
library;

import 'package:flutter/widgets.dart' show Locale;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/context_budget.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';

import 'fake_data.dart';
import '../support/reminders.dart';
import 'package:rucgo/state/dependencies.dart';

class _Fixed extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );
}

String _chunk(Map<String, Object?> delta, {String? finish}) => 'data: ${jsonEncode({
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    })}\n\n';

/// 按顺序回话，每次请求的请求体都记下来。
class _Server implements HttpClientAdapter {
  _Server(this.replies);

  final List<String> replies;
  final bodies = <Map<String, dynamic>>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<List<int>>? requestStream, Future<void>? cancelFuture) async {
    bodies.add(jsonDecode(options.data as String) as Map<String, dynamic>);
    return ResponseBody.fromString(replies[bodies.length - 1], 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 预设表里没有的模型，窗口按默认 64k 算，压缩容易触发。
class _Unlisted extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-unlisted'),
      );
}

void main() {
  test('连续几次请求：系统提示与工具定义逐字节相同，前一次的消息原样排在后一次开头', () async {
    final server = _Server([
      // 第一问第一轮：先想一下，再调工具。
      '${_chunk({'reasoning_content': '要查余额。'})}${_chunk({'tool_calls': [{'index': 0, 'id': 'c1', 'function': {'name': 'card_overview', 'arguments': '{"include":["balance"]}'}}]}, finish: 'tool_calls')}data: [DONE]\n\n',
      // 第一问第二轮：回答，带建议。
      '${_chunk({'reasoning_content': '整理。'})}${_chunk({'content': '余额 ¥86.40。\n<suggestions>["充值"]</suggestions>'}, finish: 'stop')}data: [DONE]\n\n',
      // 第二问。
      '${_chunk({'content': '好的。'}, finish: 'stop')}data: [DONE]\n\n',
    ]);
    var now = DateTime(2026, 11, 30, 10);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
      assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
      chatStoreProvider.overrideWithValue(MemoryChatStore()),
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      authSettingsProvider.overrideWith(FixedAuthSettings.new),
      checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        assistantConfigProvider.overrideWith(_Fixed.new),
        assistantClockProvider.overrideWithValue(() => now),
        chatModelFactoryProvider.overrideWithValue((config) => LlmClient(config, dio: Dio()..httpClientAdapter = server)),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(
              level: () async => StudyLevel.undergraduate,
              account: () async => CardAccount(
                  balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: ''),
            )),
      ],
    );
    addTearDown(container.dispose);
    final chat = container.read(assistantChatProvider.notifier);
    Future<void> ask(String text) async {
      chat.send(text, features: const {'booking': '空间预约'}, mainCampus: '中关村', l10n: lookupL10n(const Locale('zh')));
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    await ask('余额');
    now = now.add(const Duration(minutes: 7));
    await ask('谢谢');
    expect(server.bodies, hasLength(3));

    final tools = [for (final b in server.bodies) jsonEncode(b['tools'])];
    expect(tools.toSet(), hasLength(1));
    final messages = [
      for (final b in server.bodies) [for (final m in b['messages'] as List) jsonEncode(m)],
    ];
    expect({for (final m in messages) m.first}, {jsonEncode({'role': 'system', 'content': systemPrompt(memory: true, features: const {'booking': '空间预约'})})});
    for (var i = 1; i < messages.length; i++) {
      final before = messages[i - 1], after = messages[i];
      expect(after.length, greaterThan(before.length));
      expect(after.sublist(0, before.length), before, reason: '第 ${i + 1} 次请求改写了前面的消息');
    }
    // 会变的只在每一问的用户消息里：两问的时刻各是各的。
    final asks = [
      for (final m in server.bodies.last['messages'] as List)
        if (m['role'] == 'user') m['content'] as String,
    ];
    expect(asks[0], contains('<now>2026-11-30 周一 10:00</now>'));
    expect(asks[1], contains('<now>2026-11-30 周一 10:07</now>'));
    // 推理过程随历史原样回传；建议那一段也照原样留在历史里。
    final replies = [
      for (final m in server.bodies.last['messages'] as List)
        if (m['role'] == 'assistant') m,
    ];
    expect([for (final r in replies) r['reasoning_content']], ['要查余额。', '整理。']);
    expect(replies.last['content'], contains('<suggestions>'));
  });

  test('压缩：摘要请求与对话共用前缀（同工具、同历史，末尾加说法）；压出的新历史定下来，之后的请求原样排在开头', () async {
    String say(String text) => '${_chunk({'content': text}, finish: 'stop')}data: [DONE]\n\n';
    final server = _Server([say('a1'), say('a2'), say('a3'), say('摘要'), say('a4'), say('a5')]);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
        chatStoreProvider.overrideWithValue(MemoryChatStore()),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        assistantConfigProvider.overrideWith(_Unlisted.new),
        assistantClockProvider.overrideWithValue(() => DateTime(2026, 11, 30, 10)),
        chatModelFactoryProvider.overrideWithValue((config) => LlmClient(config, dio: Dio()..httpClientAdapter = server)),
        contextWindowProvider.overrideWithValue((_) async => null),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
      ],
    );
    addTearDown(container.dispose);
    final chat = container.read(assistantChatProvider.notifier);
    Future<void> ask(String text) async {
      chat.send(text, features: const {'booking': '空间预约'}, mainCampus: '中关村', l10n: lookupL10n(const Locale('zh')));
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    // 留下的两问加上工具定义（站点目录简版占了一大块）不能再超阈值，否则 q5 之前又压一次。
    for (final q in ['长' * 10000, '长' * 10000, '长' * 10000, '四' * 6000, 'q5']) {
      await ask(q);
    }
    expect(server.bodies, hasLength(6));
    final summary = server.bodies[3];
    expect(jsonEncode(summary['tools']), jsonEncode(server.bodies[2]['tools']));
    expect(summary['tool_choice'], 'none');
    final previous = [for (final m in server.bodies[2]['messages'] as List) jsonEncode(m)];
    final shared = [for (final m in summary['messages'] as List) jsonEncode(m)];
    expect(shared.sublist(0, previous.length), previous);
    expect((summary['messages'] as List).last['content'], summaryPrompt.trim());

    final asks = [server.bodies[4], server.bodies[5]];
    expect(jsonEncode(asks[0]['tools']), jsonEncode(server.bodies[0]['tools']));
    final before = [for (final m in asks[0]['messages'] as List) jsonEncode(m)];
    final after = [for (final m in asks[1]['messages'] as List) jsonEncode(m)];
    expect(before.first, jsonEncode({'role': 'system', 'content': systemPrompt(memory: true, features: const {'booking': '空间预约'})}));
    expect((asks[0]['messages'] as List)[1]['content'], startsWith('<conversation_summary>\n摘要\n</conversation_summary>\n'));
    expect(after.sublist(0, before.length), before);
  });

  group('用户消息的拼装', () {
    final now = DateTime(2026, 11, 30, 9, 5);

    test('对话第一条：资料、此刻、原话；没有内容的段不出现', () {
      expect(
        userMessage(now: now, week: 13, opening: [contextBlock(level: StudyLevel.graduate)], text: '明天有课吗'),
        '<context>\n身份：研究生\n</context>\n'
        '<now>2026-11-30 周一 09:05，第 13 周</now>\n'
        '<user_message>\n明天有课吗\n</user_message>',
      );
    });

    test('之后的每一条只带此刻和原话；有变化时写在 updates 里', () {
      expect(userMessage(now: now, text: '好'), '<now>2026-11-30 周一 09:05</now>\n<user_message>\n好\n</user_message>');
      expect(
        userMessage(now: now, text: '好', updates: const ['常用地点「宿舍」改为：知行3号楼']),
        contains('<updates>\n- 常用地点「宿舍」改为：知行3号楼\n</updates>'),
      );
    });

    test('学院跟在身份后面；不是学生的写所在单位，取不到不写', () {
      String context(StudyLevel? level, String? org) => contextBlock(level: level, organization: org).text;
      expect(context(StudyLevel.undergraduate, '信息学院'), '身份：本科生\n学院：信息学院');
      expect(context(StudyLevel.other, '图书馆'), contains('所在单位：图书馆'));
      expect(context(StudyLevel.graduate, null), isNot(contains('学院：')));
      expect(context(null, null), '身份：身份未知');
    });

    test('有卡片操作：app_events 排在用户原话前面，一条一行', () {
      final text = userMessage(now: now, events: const ['撤销了 A。', '提交了 B。'], text: '好');
      expect(text, contains('<app_events>\n- 撤销了 A。\n- 提交了 B。\n</app_events>\n<user_message>'));
    });

    test('系统提示里没有会变的东西', () {
      for (final memory in [true, false]) {
        final prompt = systemPrompt(memory: memory);
        for (final tag in ['<role>', '<input_format>', '<tools>', '<actions>', '<workspace>', '<skills>', '<components>', '<citations>', '<response_style>']) {
          expect(prompt, contains(tag));
        }
        expect(prompt.contains('<memory_use>'), memory);
        expect(prompt.contains('<memory>'), memory);
      }
    });

    test('接着问的建议不重复刚做完的事', () {
      expect(systemPrompt(memory: true), contains('不重复刚做完的事'));
    });
  });
}
