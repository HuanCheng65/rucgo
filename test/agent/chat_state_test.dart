import 'dart:convert';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';

import 'fake_data.dart';
import 'scripted_model.dart';
import '../support/reminders.dart';
import 'package:rucgo/state/dependencies.dart';

class _Switchable extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => ready;

  static const ready = AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );

  void set(AssistantConfig config) => state = AsyncData(config);
}

void main() {
  late ProviderContainer container;
  late ScriptedModel model;

  ProviderContainer make(ScriptedModel m, FakeData data) {
    model = m;
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Switchable.new),
        chatModelFactoryProvider.overrideWithValue((_) => m),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => data),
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

  ReplyTurn last() => container.read(assistantChatProvider).turns.last as ReplyTurn;

  test('模型自己参数给错、改了再调：不算没查到，不给重试', () async {
    container = make(
      ScriptedModel([
        [calls([('c1', 'card_overview', {'include': ['water']})])],
        [calls([('c2', 'card_overview', {'include': ['balance']})])],
        [const TextDelta('余额 ¥86.40。'), done],
      ]),
      FakeData(
        level: () async => StudyLevel.undergraduate,
        account: () async =>
            CardAccount(balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: ''),
      ),
    );
    await say('余额');
    final steps = last().steps;
    expect(steps.first.run!.failure, contains('只能是'));
    expect([for (final s in steps) s.failed], [false, false]);
  });

  test('回答追问时出了错：问题还悬着，下一句话仍作为那次调用的结果发回去', () async {
    container = make(
      ScriptedModel([
        [calls([('a1', 'ask_user', {'question': '哪个时段？', 'options': ['14:00', '16:00']})])],
        [const TextDelta('好。'), done],
      ]),
      FakeData(level: () async => StudyLevel.undergraduate),
    );
    await say('约研讨间');
    expect(last().ask?.question, '哪个时段？');

    final notifier = container.read(assistantConfigProvider.notifier) as _Switchable;
    notifier.set(const AssistantConfig(
      provider: LlmProvider.deepseek,
      llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: '', model: 'deepseek-flash'),
    ));
    await say('14:00');
    expect(last().status, ReplyStatus.failed);

    notifier.set(_Switchable.ready);
    await say('14:00');
    final sent = model.requests.last;
    expect(sent.last.role, ChatRole.tool);
    expect(sent.last.toolCallId, 'a1');
    // 回答可能隔天才来：带上此刻，「明天」才换算得对。
    final answer = jsonDecode(sent.last.content) as Map<String, dynamic>;
    expect(answer['answer'], '14:00');
    expect(answer['now'], matches(RegExp(r'^\d{4}-\d{2}-\d{2} 周. \d{2}:\d{2}')));
    expect(sent.where((m) => m.role == ChatRole.user), hasLength(1));
  });
}
