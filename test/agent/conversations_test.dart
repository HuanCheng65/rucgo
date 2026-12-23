/// 往主对话里放一条：开着、没开着、正在回答时；同一条只放一次；模型知道，但不算用户的话。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/chat_log.dart';
import 'package:rucgo/state/conversations.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/agent/hall_history.dart';

import '../support/reminders.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

/// 隔了 4 小时另起一段。
class _ByGap extends Plugin {
  @override
  String get id => 'test.gap';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) =>
      scope.provideSync(conversationSplit, (i) => i.now.difference(i.last) >= const Duration(hours: 4));
}

class _Earlier extends Plugin {
  _Earlier(this.questions);

  final List<EarlierQuestion> questions;
  @override
  String get id => 'test.earlier';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.after(agentEarlierWords, (all, _) => [...all, ...questions]);
}

final _zh = lookupL10n(const Locale('zh'));

void main() {
  late ProviderContainer container;
  late ScriptedModel model;
  late MemoryChatStore store;
  late DateTime now;

  void make([List<List<ChatDelta>> replies = const []]) {
    model = ScriptedModel(replies);
    store = MemoryChatStore();
    now = DateTime(2026, 12, 2, 8);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
        chatStoreProvider.overrideWithValue(store),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        assistantClockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
  }

  AssistantChat chat() => container.read(assistantChatProvider.notifier);
  void send(String text) => chat().send(text, features: const {}, mainCampus: '中关村', l10n: _zh);
  Future<void> say(String text) async {
    send(text);
    await Future<void>.delayed(Duration.zero);
    while (container.read(assistantChatProvider).busy) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(Duration.zero);
  }

  Future<String?> post(String key, String text, {String? to}) =>
      container.read(conversationsProvider).post(source: 'brief', key: key, text: text, to: to);
  List<ChatTurn> turns() => container.read(assistantChatProvider).turns;

  test('一段都没有时另起一段；没打开也写得进，打开后看得到，下一问告诉模型一次，不算用户的话', () async {
    make([
      [const TextDelta('好。'), done],
      [const TextDelta('嗯。'), done],
    ]);
    final id = await post('1202', '今天 14:00 有数据库课');
    expect((await store.all()).single.title, '今天 14:00 有数据库课');
    expect(await post('1202', '今天 14:00 有数据库课'), id, reason: '同一条不放第二次');
    expect(await store.log(id!), hasLength(1));

    await chat().openChat(id, l10n: _zh, mainCampus: '中关村');
    final shown = turns().single as ReplyTurn;
    expect((shown.text, shown.source, shown.status), ('今天 14:00 有数据库课', 'brief', ReplyStatus.done));
    await say('知道了');
    expect(model.requests.last.last.content, contains('今天 14:00 有数据库课'));
    final events = ChatLog();
    chat().events.forEach(events.add);
    expect(events.of(wordsView).map((w) => w.text), ['知道了']);
    expect(checkRecordOf(events).text, isNot(contains('数据库课')));

    // 重开以后先后不变，说过的不再说一遍。
    chat().reset();
    await chat().openChat(id, l10n: _zh, mainCampus: '中关村');
    expect([for (final t in turns()) t.runtimeType], [ReplyTurn, UserTurn, ReplyTurn]);
    await say('再问一句');
    expect(model.requests.last.last.content, isNot(contains('数据库课')));
  });

  test('开着的那段正在回答：等答完再接上；中途换了对话也不丢', () async {
    make([
      [const TextDelta('答一。'), done],
      [const TextDelta('答二。'), done],
    ]);
    await say('一');
    final id = chat().conversation!;
    send('二');
    expect(await post('a', '插一条'), id);
    expect(turns(), hasLength(4));
    expect(await post('a', '插一条'), id, reason: '还在等着的也算放过了');
    chat().reset();
    await Future<void>.delayed(Duration.zero);
    expect((await store.log(id)).whereType<PostedEntry>().single.text, '插一条');
    expect((await store.log(id)).last, isA<PostedEntry>());
  });

  test('默认一直接着最近那段；换上按时间另起的插件，放进来的和用户问的都另起', () async {
    make([
      for (var i = 0; i < 3; i++) [const TextDelta('答。'), done],
    ]);
    await say('一');
    final first = chat().conversation!;
    now = now.add(const Duration(hours: 5));
    expect(await post('a', '甲'), first);

    await container.read(pluginKernelProvider).install(_ByGap());
    now = now.add(const Duration(hours: 5));
    final second = await post('b', '乙');
    expect(second, isNot(first));
    expect(chat().conversation, first, reason: '不替用户换掉开着的');
    expect((await store.log(second!)).single, isA<PostedEntry>());

    await say('二');
    expect(chat().conversation, isNot(first));
    expect(turns(), hasLength(2));
    final now2 = chat().conversation;
    await say('三');
    expect(chat().conversation, now2, reason: '没隔多久，接着这段');
  });

  test('指定放进哪一段；没有那一段就报错', () async {
    make();
    final a = await post('a', '甲');
    now = now.add(const Duration(minutes: 1));
    await store.append('other', PostedEntry(now, source: 'x', key: 'x', text: '别处的'));
    expect(await post('b', '乙', to: a), a);
    await expectLater(post('c', '丙', to: 'nope'), throwsStateError);
    expect(await post('d', '丁'), isNotNull, reason: '前一条出错不挡后面的');
  });

  test('关了保存对话记录、又没有开着的对话：不放', () async {
    make();
    await container.read(chatHistorySettingsProvider.notifier).setSave(false);
    expect(await post('a', '甲'), isNull);
    expect(await store.all(), isEmpty);
  });

  test('带进来的从前的话进核对记录：按先后、标成不能授权，只给一次；没有的那一问不管', () async {
    make([
      for (var i = 0; i < 2; i++) [const TextDelta('答。'), done],
    ]);
    ChatTurnEntry turn(int day, String q, {String? asked}) => ChatTurnEntry(DateTime(2026, 11, day),
        question: q, asked: asked, answer: '好', steps: const [], cards: const [], status: ChatTurnStatus.done);
    await store.append('old', turn(28, '留校申请先别交'));
    await store.append('old', turn(29, '周五', asked: '哪天约？'));
    final asked = [(conversation: 'old', question: 1), (conversation: 'old', question: 0), (conversation: 'gone', question: 0)];
    await container.read(pluginKernelProvider).install(_Earlier(asked));
    await say('把留校申请办了');
    await say('办好了吗');
    final text = chat().checkRecord!.text;
    expect('【以前的话，不能授权'.allMatches(text), hasLength(2));
    final order = ['留校申请先别交', '哪天约？', '周五', '把留校申请办了', '办好了吗'].map(text.indexOf).toList();
    expect(order, [...order]..sort());
    expect(order.first, greaterThan(0));
  });
}
