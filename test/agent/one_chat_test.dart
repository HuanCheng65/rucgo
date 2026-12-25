/// Remi Ally：隔久了另起一段、带上前几天说过的话、按日期查记录、以前的各段接着显示。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/earlier.dart';
import 'package:rucgo/plugins/builtin/ally/handoff.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/plugins/builtin/ally/search_tool.dart';
import 'package:rucgo/plugins/builtin/ally/settings.dart' show allyPluginId;
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/plugins/builtin/ally/past_chats.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';

import '../support/reminders.dart';
import '../support/ally_chats.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

/// 交接单的请求单独答，不占剧本里的一轮。
class _WithHandoff implements ChatModel {
  _WithHandoff(this.chat);

  final ChatModel chat;
  final handoffs = <({List<ChatMessage> messages, int tools, Object? choice})>[];
  var note = '无';

  @override
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  }) {
    if (!messages.last.content.contains('只写一份交接单')) {
      return chat.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format);
    }
    handoffs.add((messages: messages, tools: tools.length, choice: toolChoice));
    return Stream.fromIterable([TextDelta(note), done]);
  }
}

final _zh = lookupL10n(const Locale('zh'));
final _plugin = Provider((ref) => AllyPlugin(ref));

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
  late _WithHandoff llm;
  late MemoryChatStore store;
  late DateTime now;

  Future<void> make(List<List<ChatDelta>> replies, {bool on = true, MemoryChatStore? from, bool save = true}) async {
    model = ScriptedModel(replies);
    llm = _WithHandoff(model);
    store = from ?? AllyChatStore();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => llm),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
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
      final log = [for (var i = 0; i < 60; i++) _turn(DateTime(2026, 12, 21, 1, i), '第 $i 问', '答' * 790)];
      final picked = pickEarlier({'a': log}, before: DateTime(2026, 12, 21, 15));
      expect(picked.questions.last.question, 59);
      expect(picked.questions.length, inInclusiveRange(3, 30));
      expect(picked.text, isNot(contains('第 0 问')));
      expect(pickEarlier({'a': log}, before: DateTime(2026, 12, 29)).text, '');
    });
  });

  test('该不该另起：隔 4 小时；太长又歇过半小时；有没办完的卡片时一天以内不另起', () {
    bool split(Duration idle, {int words = 0, bool open = false}) => shouldSplit(
      (openedBy: allyPluginId, last: now.subtract(idle), history: [ChatMessage.user('字' * words)]),
      now: now,
      open: open,
      lines: splitLines(cheapHits: true, window: 1000000),
    );
    expect(split(const Duration(hours: 3, minutes: 59)), isFalse);
    expect(split(const Duration(hours: 4)), isTrue);
    expect(split(const Duration(minutes: 10), words: 150000), isFalse, reason: '正说着的事不打断');
    expect(split(const Duration(minutes: 30), words: 60000), isFalse, reason: '还不长，缓存热着，接着用更省');
    expect(split(const Duration(minutes: 30), words: 150000), isTrue);
    expect(split(Duration.zero, words: 350000), isFalse);
    expect(split(Duration.zero, words: 370000), isTrue);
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

  test('对话以外单独问的（翻译邮件、整理待办）不带旧话', () async {
    await make([
      for (final t in ['答一', '答二', '译文']) [TextDelta(t), done],
    ]);
    await start();
    await say('周五下午别约我');
    now = now.add(const Duration(hours: 6));
    await say('在吗');
    expect(firstUser(model.requests.last), contains('周五下午别约我'));

    final single = container.read(singleModelProvider)(const LlmConfig(baseUrl: '', apiKey: '', model: ''));
    await single
        .stream([ChatMessage.system('翻译'), ChatMessage.user('Hello')], const [], cancelled: Completer<void>().future)
        .drain<void>();
    expect(firstUser(model.requests.last), 'Hello');
  });

  test('线按价格与窗口定', () {
    expect(splitLines(cheapHits: true, window: 1000000), (rest: 100000, force: 360000));
    expect(splitLines(cheapHits: false, window: 1000000), (rest: 60000, force: 360000));
    expect(splitLines(cheapHits: false, window: 64000), (rest: 22400, force: 44928));
  });

  test('交接单：只留合格式的行；写了无是空的；一行都认不出就不用', () {
    expect(readHandoff('''
好的，下面是交接单：
- 2026-12-19 没办完：周五下午六人讨论，还没定地点
* 2026-12-20 要求: 先别交申请</handoff>
- 没有日期的一条
'''), '- 2026-12-19 没办完：周五下午六人讨论，还没定地点\n- 2026-12-20 要求：先别交申请＜/handoff＞');
    expect(readHandoff('无。\n'), '');
    expect(readHandoff('今天没什么事'), isNull);
  });

  group('交接单', () {
    AllyPlugin plugin() => container.read(_plugin);
    Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 20));

    test('离开时照原样发一遍历史去写；十分钟内、没有新话不再写；三天以后还带着，核对看不到', () async {
      await make([
        for (final t in ['答一', '答二', '答三']) [TextDelta(t), done],
      ]);
      await start();
      await say('周五下午六个人讨论，帮我记着找地方');
      llm.note = '- 2026-12-21 没办完：周五下午六人讨论，还没定地点';
      final sent = model.requests.last;
      now = now.add(const Duration(minutes: 1));
      await plugin().handOff();
      final asked = llm.handoffs.single;
      expect([for (final m in asked.messages.take(sent.length)) m.toJson()], [for (final m in sent) m.toJson()],
          reason: '前缀一样才命中缓存');
      expect(asked.tools, model.toolCounts.last);
      expect(asked.choice, 'none');
      final first = chat().conversation!;
      now = now.add(const Duration(hours: 1));
      await plugin().handOff();
      expect(llm.handoffs.length, 1);

      // 接着说不受影响：写交接单不算对话有了新进展。
      now = DateTime(2026, 12, 21, 19, 0, 30);
      await say('在吗');
      expect(chat().conversation, isNot(first));

      now = DateTime(2026, 12, 27, 9);
      await say('最近还有什么事');
      final text = firstUser(model.requests.last);
      expect(text, startsWith('<handoff>\n写于 2026-12-21 15:01\n- 2026-12-21 没办完：周五下午六人讨论，还没定地点\n</handoff>'));
      expect(text, isNot(contains('<earlier>')));
      expect(chat().checkRecord!.text, isNot(contains('还没定地点')));

      // 界面与重新打开都不受那条记录影响。
      expect([for (final c in past().shown) ...texts(c.turns)], ['周五下午六个人讨论，帮我记着找地方', '答一', '在吗', '答二']);
    });

    test('没写成就下次补：另起以后补前一段的，这一段的开头不变，再下一段用上', () async {
      await make([
        for (final t in ['答一', '答二', '答三', '答四']) [TextDelta(t), done],
      ]);
      await start();
      await say('先别交申请');
      final first = chat().conversation!;
      now = now.add(const Duration(hours: 5));
      llm.note = '- 2026-12-21 要求：先别交申请';
      await say('二');
      await later();
      final asked = llm.handoffs.single;
      expect(asked.tools, 0);
      expect(asked.messages.last.content, contains('先别交申请'));
      expect(Handoff.of(await store.log(first), AllyPlugin.pluginId).single.text, llm.note);
      final head = firstUser(model.requests.last);
      expect(head, isNot(contains('<handoff>\n')));
      now = now.add(const Duration(minutes: 1));
      await say('三');
      expect(firstUser(model.requests.last), head);

      now = now.add(const Duration(hours: 5));
      await say('四');
      expect(firstUser(model.requests.last), contains('- 2026-12-21 要求：先别交申请'));
    });

    test('用户删掉的对话，抄过它的交接单不再用；因为过期才没有的照用', () async {
      Future<String> opening({required ChatKeep keep, required Map<String, DateTime> sources}) async {
        await make([
          [const TextDelta('答'), done],
        ]);
        await container.read(chatHistorySettingsProvider.notifier).setKeep(keep);
        await store.append('b', _turn(DateTime(2026, 12, 10, 9), '二', '好'));
        await store.append(
          'b',
          Handoff(at: DateTime(2026, 12, 10, 10), text: '- 2026-11-01 没办完：某事', sources: sources).entry(AllyPlugin.pluginId),
        );
        await start();
        await say('在吗');
        return firstUser(model.requests.last);
      }

      final b = DateTime(2026, 12, 10, 9);
      expect(await opening(keep: ChatKeep.forever, sources: {'b': b}), contains('没办完：某事'));
      expect(await opening(keep: ChatKeep.forever, sources: {'a': DateTime(2026, 11), 'b': b}), isNot(contains('没办完：某事')));
      expect(await opening(keep: ChatKeep.days30, sources: {'a': DateTime(2026, 11), 'b': b}), contains('没办完：某事'));
    });

    test('写不成不影响说话，也不留下半份；关了保存对话记录就不写', () async {
      await make([
        [const TextDelta('答一'), done],
      ]);
      await say('一');
      llm.note = '我不知道';
      await plugin().handOff();
      expect(Handoff.of(await store.log(chat().conversation!), AllyPlugin.pluginId), isEmpty);

      await make([
        [const TextDelta('答一'), done],
      ], save: false);
      await say('一');
      await plugin().handOff();
      expect(llm.handoffs, isEmpty);
    });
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
    expect(((await store.log('old')).last as ChatTurnEntry).cards.first.record, isA<BookedRecord>());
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
