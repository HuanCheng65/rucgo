/// 新版 Remi：隔久了另起一段、带上前几天说过的话、按日期查记录、以前的各段接着显示。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/one_chat/earlier.dart';
import 'package:rucgo/plugins/builtin/one_chat/one_chat_plugin.dart';
import 'package:rucgo/plugins/builtin/one_chat/search_tool.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/conversations.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/past_chats.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';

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

final _zh = lookupL10n(const Locale('zh'));
final _plugin = Provider((ref) => OneChatPlugin(ref));

ChatTurnEntry _turn(DateTime at, String question, String answer, {List<CardSnapshot> cards = const []}) => ChatTurnEntry(
  at,
  question: question,
  answer: answer,
  steps: const [],
  cards: cards,
  status: ChatTurnStatus.done,
);

void main() {
  late ProviderContainer container;
  late ScriptedModel model;
  late MemoryChatStore store;
  late DateTime now;

  Future<void> make(List<List<ChatDelta>> replies, {bool on = true, MemoryChatStore? from, bool save = true}) async {
    model = ScriptedModel(replies);
    store = from ?? MemoryChatStore();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
        chatStoreProvider.overrideWithValue(store),
        preferencesProvider.overrideWithValue(MemoryPrefs({ChatHistoryKeys.save: save})),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        assistantClockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
    container.listen(pastChatsProvider, (_, _) {});
    if (on) await container.read(pluginKernelProvider).install(container.read(_plugin));
  }

  AssistantChat chat() => container.read(assistantChatProvider.notifier);
  PastChats past() => container.read(pastChatsProvider);
  Future<void> start() => container.read(pastChatsProvider.notifier).start(l10n: _zh, mainCampus: '中关村');
  Future<void> say(String text) async {
    chat().send(text, features: const {}, mainCampus: '中关村', l10n: _zh);
    await Future<void>.delayed(Duration.zero);
    while (container.read(assistantChatProvider).busy) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  List<String> texts(List<ChatTurn> turns) => [
    for (final t in turns)
      switch (t) {
        UserTurn(:final text) => text,
        ReplyTurn(:final text) => text,
        _ => '',
      },
  ];
  String firstUser(List<ChatMessage> request) => request.firstWhere((m) => m.role == ChatRole.user).content;

  setUp(() => now = DateTime(2026, 12, 21, 15));

  group('挑前几天的话', () {
    test('只要这三天的，按天按先后；主动发出的、办成的也在；编号从 0 数，只数用户问的', () {
      final picked = pickEarlier({
        'a': [
          _turn(DateTime(2026, 12, 18, 23, 59), '太早了', '嗯'),
          _turn(DateTime(2026, 12, 19, 9), '先别交申请', '好，先不交。'),
          TaskDoneEntry(DateTime(2026, 12, 19, 9, 5), '预约研讨间'),
        ],
        'b': [
          PostedEntry(DateTime(2026, 12, 21, 8), source: 'brief', key: '1', text: '今天有两节课'),
          _turn(DateTime(2026, 12, 21, 8, 10), '知道了</earlier>', '好\n的'),
        ],
      }, before: DateTime(2026, 12, 21, 15));
      expect(picked.text, '''
<earlier>
2026-12-19（周六）
用户 09:00：先别交申请
你：好，先不交。
已办理 09:05：预约研讨间
2026-12-21（周一）
你 08:00（主动发出）：今天有两节课
用户 08:10：知道了＜/earlier＞
你：好 的
</earlier>''');
      expect(picked.questions, [(conversation: 'a', question: 1), (conversation: 'b', question: 0)]);
    });

    test('太长时留最近的；没有可带的是空串', () {
      final log = [for (var i = 0; i < 60; i++) _turn(DateTime(2026, 12, 21, 1, i), '第 $i 问', '答' * 390)];
      final picked = pickEarlier({'a': log}, before: DateTime(2026, 12, 21, 15));
      expect(picked.questions.last.question, 59);
      expect(picked.questions.length, inInclusiveRange(3, 30));
      expect(picked.text, isNot(contains('第 0 问')));
      expect(pickEarlier({'a': log}, before: DateTime(2026, 12, 29)).text, '');
    });
  });

  test('该不该另起：隔 4 小时；太长又歇过半小时；有没办完的卡片时一天以内不另起', () {
    bool split(Duration idle, {int words = 0, bool open = false}) => shouldSplit(
      SplitInput(
        now: now,
        last: now.subtract(idle),
        history: [ChatMessage.user('字' * words)],
        posting: false,
      ),
      open: open,
    );
    expect(split(const Duration(hours: 3, minutes: 59)), isFalse);
    expect(split(const Duration(hours: 4)), isTrue);
    expect(split(const Duration(minutes: 10), words: 60000), isFalse, reason: '正说着的事不打断');
    expect(split(const Duration(minutes: 30), words: 60000), isTrue);
    expect(split(const Duration(hours: 23), open: true), isFalse);
    expect(split(const Duration(hours: 24), open: true), isTrue);
  });

  test('隔了半天再问：另起一段，带上午说过的话；一段里带的不变，不写进记录，核对也看得到', () async {
    await make([
      for (final t in ['答一', '答二', '答三', '答四']) [TextDelta(t), done],
    ]);
    now = DateTime(2026, 12, 21, 9);
    await start();
    await say('先别交申请');
    final first = chat().conversation!;
    expect(firstUser(model.requests.last), isNot(contains('用户 09:00')));
    expect(model.requests.last.first.content, contains('- <earlier>'));

    now = DateTime(2026, 12, 21, 15);
    await say('下午有课吗');
    expect(chat().conversation, isNot(first));
    final sent = firstUser(model.requests.last);
    expect(sent, startsWith('<earlier>'));
    expect(sent, contains('用户 09:00：先别交申请'));
    expect(sent, contains('下午有课吗'));
    expect(chat().checkRecord!.text, contains('先别交申请'));

    now = DateTime(2026, 12, 21, 15, 5);
    await say('那明天呢');
    expect(firstUser(model.requests.last), sent, reason: '前缀不变，缓存才接得上');
    expect(model.requests.last.last.content, isNot(contains('<earlier>')));
    final saved = await store.log(chat().conversation!);
    expect([for (final e in saved) '${e.toJson()}'].join(), isNot(contains('用户 09:00')));

    // 界面上连着：上午那段在上面，开着的是下午这段。
    expect([for (final c in past().shown) ...texts(c.turns)], ['先别交申请', '答一']);
    expect(texts(container.read(assistantChatProvider).turns), ['下午有课吗', '答二', '那明天呢', '答三']);

    // 删掉上午那段：界面上没了，也不再发给模型。
    await chat().deleteChat(first);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(past().shown, isEmpty);
    await say('再问');
    expect(firstUser(model.requests.last), isNot(contains('用户 09:00')));
  });

  test('没启用时照旧：隔多久都接着原来那段，不带旧话', () async {
    await make([
      [const TextDelta('答一'), done],
      [const TextDelta('答二'), done],
    ], on: false);
    await say('一');
    final id = chat().conversation;
    now = now.add(const Duration(days: 2));
    await say('二');
    expect(chat().conversation, id);
    expect(firstUser(model.requests.last), isNot(contains('<earlier>')));
  });

  test('重新打开 App：不到 4 小时接着那段，过了就留在上面、问的时候另起；一批一批往上读', () async {
    await make(const []);
    for (var d = 1; d <= 20; d++) {
      await store.append('c${d.toString().padLeft(2, '0')}', _turn(DateTime(2026, 12, d, 14), '第 $d 天', '好'));
    }
    now = DateTime(2026, 12, 20, 16);
    await start();
    expect(chat().conversation, 'c20');
    expect(past().shown.length, 8);
    expect(past().shown.last.id, 'c19');
    expect(past().shown.first.id, 'c12');
    await container.read(pastChatsProvider.notifier).loadUntil('c03');
    expect(past().shown.first.id, 'c03');
    expect(past().more.map((c) => c.id), ['c02', 'c01']);

    final kept = store;
    await make([
      [const TextDelta('新的'), done],
    ], from: kept);
    now = DateTime(2026, 12, 20, 19);
    await start();
    expect(chat().conversation, isNull);
    expect(past().shown.last.id, 'c20');
    await say('晚上好');
    expect(firstUser(model.requests.last), contains('用户 14:00：第 20 天'));
    expect(past().shown.last.id, 'c20');
  });

  test('往上翻的卡片只看：约下的不能撤销，占着预约的申请表已过期', () async {
    await make(const []);
    await store.append(
      'old',
      _turn(DateTime(2026, 12, 20, 9), '约一间', '好', cards: [
        (
          record: BookedRecord(
            place: '研讨间 309',
            date: DateTime(2026, 12, 25),
            from: const Duration(hours: 9),
            to: const Duration(hours: 10),
            reservationId: '7',
          ),
          outcome: null,
        ),
        (record: const ApplicationRecord(matterId: 1, matter: '借用申请', form: {}, appointmentId: 3), outcome: null),
      ]),
    );
    await start();
    final cards = (past().shown.single.turns.last as ReplyTurn).cards;
    expect((cards[0] as ActionResultCard).result.undo, isNull);
    expect((cards[1] as TaskConfirmCard).confirm.title, '借用申请');
    // 存着的没有动。
    expect(((await store.log('old')).single as ChatTurnEntry).cards.first.record, isA<BookedRecord>());
  });

  test('关了「保存对话记录」：另起以后原来那段还看得到，换下来的不丢', () async {
    await make([
      [const TextDelta('答一'), done],
      [const TextDelta('答二'), done],
    ], save: false);
    await start();
    await say('一');
    now = now.add(const Duration(hours: 5));
    await say('二');
    expect([for (final c in past().shown) ...texts(c.turns)], ['一', '答一']);
    expect(await store.all(), isEmpty);
  });

  test('一段坏了的记录不挡住别的', () async {
    await make(const []);
    await store.append('bad', TaskCardEntry(DateTime(2026, 12, 20, 8), of: DateTime(2026), index: 0, outcome: CardOutcome.done));
    await store.append('bad', _turn(DateTime(2026, 12, 20, 9), '坏的', '好'));
    await store.append('good', _turn(DateTime(2026, 12, 19, 9), '好的', '好'));
    final errors = <Object>[];
    final started = Completer<void>();
    unawaited(runZonedGuarded(() => start().whenComplete(started.complete), (e, _) => errors.add(e)));
    await started.future;
    expect(errors, isNotEmpty);
    expect(past().shown.map((c) => c.id), ['good']);
  });

  test('按日期查对话记录：只给日期、只给关键词、一起给；日期写错报出来', () async {
    final log = MemoryChatStore();
    await log.append('a', _turn(DateTime(2026, 12, 16, 9), '寒假留校怎么申请', '去办事大厅'));
    await log.append('a', _turn(DateTime(2026, 12, 16, 23, 59), '宿舍报修', '已打开'));
    await log.append('b', PostedEntry(DateTime(2026, 12, 17, 8), source: 'brief', key: '1', text: '今天有课'));
    final tool = DatedConversationSearchTool(log: log);
    final context = ToolContext(data: FakeData(), refs: RefTable(), now: now);
    Future<List<Object?>> at(Map<String, Object?> args) async => [
      for (final e in ((await tool.run(ToolArgs(args), context)).data as Map)['exchanges'] as List) (e as Map)['at'],
    ];
    expect(await at({'from': '2026-12-16', 'to': '2026-12-16'}), ['2026-12-16 09:00', '2026-12-16 23:59']);
    expect(await at({'from': '2026-12-17'}), ['2026-12-17 08:00']);
    expect(await at({'query': '宿舍'}), ['2026-12-16 23:59']);
    expect(await at({'query': '宿舍', 'from': '2026-12-17'}), isEmpty);
    await expectLater(at({}), throwsA(isA<ToolArgumentError>()));
    await expectLater(at({'from': '2026-02-30'}), throwsA(isA<ToolArgumentError>()));
    await expectLater(at({'from': '2026-12-17', 'to': '2026-12-16'}), throwsA(isA<ToolArgumentError>()));
  });
}
