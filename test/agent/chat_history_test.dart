import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/agents.dart' show ChildOutcome, ChildPart;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task.dart' show AgentTask;
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/chat_log.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';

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

ChatTurnEntry _turn(DateTime at, String q, String a, {List<CardSnapshot> cards = const [], String? asked}) =>
    ChatTurnEntry(at, question: q, answer: a, asked: asked, steps: const [], cards: cards, status: ChatTurnStatus.done);

void main() {
  group('存储', () {
    test('删对话：只在其中说到的单独办的事一起删，别处还说到的、自动任务留着', () async {
      final store = MemoryChatStore();
      final tasks = MemoryTaskStore();
      AgentTask task(String id, {bool spawned = true}) =>
          AgentTask(id: id, name: id, spawned: spawned, created: DateTime(2026, 12, 1), wakes: const []);
      for (final id in ['1001', '1002']) {
        await tasks.put(task(id));
      }
      await tasks.put(task('1003', spawned: false));
      ChildPart part(String id) => ChildPart(kind: 'general', id: id, name: id, outcome: ChildOutcome.done);
      PostedEntry told(List<String> ids) => PostedEntry(DateTime(2026, 12, 1),
          source: 's', key: ids.join(), text: '办好了', children: [for (final id in ids) part(id)]);
      await store.append('a', told(['1001', '1002', '1003']));
      await store.append('b', told(['1002']));
      final halted = <String>[];
      await deleteChats(store, tasks, ['a'], halt: (id) async => halted.add(id));
      expect(halted, ['1001']);
      expect([for (final t in await tasks.all()) t.id], unorderedEquals(['1002', '1003']));
      expect([for (final c in await store.all()) c.id], ['b']);
    });

    test('一段一个文件；标题取第一问、改名后取新名；结果取最后一张卡的最后样子；删一段、删光、大小', () async {
      final dir = await Directory.systemTemp.createTemp('chats');
      addTearDown(() => dir.delete(recursive: true));
      final store = FileChatStore(Directory('${dir.path}/chats'));
      final booked = (
        record: BookedRecord(place: '立德 309', date: DateTime(2026, 12, 4), from: const Duration(hours: 19), to: const Duration(hours: 21), people: 3, reservationId: 'r1'),
        outcome: null,
      );
      await store.append('a', _turn(DateTime(2026, 12, 1, 9), '约研讨间', '已约好', cards: [booked]));
      await store.append('b', _turn(DateTime(2026, 12, 2, 9), '余额', '¥86.40'));
      await store.append(
          'a', ChatCardsEntry(DateTime(2026, 12, 2, 10), of: DateTime(2026, 12, 1, 9), cards: [(record: booked.record, outcome: CardOutcome.undone)]));
      var all = await FileChatStore(Directory('${dir.path}/chats')).all();
      expect([for (final c in all) c.id], ['a', 'b']);
      expect(all.first.title, '约研讨间');
      expect(all.first.result, ChatResult.cancelled);
      expect(all.last.result, isNull);

      // 改名不算新进展：不挪到前面。
      await store.append('b', ChatTitleEntry(DateTime(2026, 12, 2, 11), '查余额'));
      all = await store.all();
      expect([for (final c in all) c.id], ['a', 'b']);
      expect(all.last.title, '查余额');
      File('${store.filesDir('a')}/名单.xlsx')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(4000, 0));
      File('${store.workDir('b')}/统计/图.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(9000, 0));
      final sizes = await store.sizes();
      expect(sizes.keys, unorderedEquals(['a', 'b']));
      expect(sizes['a'], inInclusiveRange(4001, 8999));
      expect(sizes['b'], greaterThan(9000));
      await store.delete('a');
      expect([for (final c in await store.all()) c.id], ['b']);
      await store.clear();
      expect(await store.all(), isEmpty);
      expect(await store.sizes(), isEmpty);
    });

    test('文件里有写了一半的残行：跳过损坏行，正常读取其余记录', () async {
      final dir = await Directory.systemTemp.createTemp('chats-corrupt');
      addTearDown(() => dir.delete(recursive: true));
      final store = FileChatStore(Directory('${dir.path}/chats'));
      await store.append('ok', _turn(DateTime(2026, 12, 1, 9), '余额', '¥86.40'));
      File('${dir.path}/chats/ok.jsonl').writeAsStringSync('{"broken": \n', mode: FileMode.append);
      final all = await store.all();
      expect(all, hasLength(1));
      expect(all.single.title, '余额');
      expect(await store.log('ok'), hasLength(1));
    });

    test('以前「使用记忆」的问答存档迁进来：每问一条只有文字的记录，迁完删掉旧目录；历史由文字连成', () async {
      final dir = await Directory.systemTemp.createTemp('chats');
      addTearDown(() => dir.delete(recursive: true));
      final old = Directory('${dir.path}/conversations')..createSync();
      File('${old.path}/20261201-090000.jsonl').writeAsStringSync([
        jsonEncode({'at': '2026-12-01T09:00:00.000', 'q': '约 B301', 'a': '已约好 B301 14:00'}),
        jsonEncode({'at': '2026-12-01T09:05:00.000', 'q': '取消吧', 'a': '已取消。'}),
        '',
      ].join('\n'));
      final store = MemoryChatStore();
      await migrateOldConversations(old, store);
      expect(old.existsSync(), isFalse);
      final log = await store.log('20261201-090000');
      expect([for (final e in log) (e as ChatTurnEntry).question], ['约 B301', '取消吧']);
      expect([for (final m in chatHistory(log)) m.role], [ChatRole.user, ChatRole.assistant, ChatRole.user, ChatRole.assistant]);
      // 再迁一次什么也不做。
      await migrateOldConversations(old, store);
      expect(await store.log('20261201-090000'), hasLength(2));
    });

    test('保存期限：最后一条早于期限的删掉，开着的那段不删；永久不删', () async {
      final store = MemoryChatStore();
      await store.append('old', _turn(DateTime(2026, 10, 1), '旧', '答'));
      await store.append('open', _turn(DateTime(2026, 10, 1), '开着的', '答'));
      await store.append('new', _turn(DateTime(2026, 11, 20), '新', '答'));
      final now = DateTime(2026, 12, 2);
      await pruneChats(store, MemoryTaskStore(), ChatKeep.forever, now: now);
      expect(await store.all(), hasLength(3));
      await pruneChats(store, MemoryTaskStore(), ChatKeep.days30, now: now, except: 'open');
      expect({for (final c in await store.all()) c.id}, {'open', 'new'});
    });

    test('核对记录由记录重建：原话、回答连同提问、办成的几步按先后', () {
      final log = ChatLog();
      eventsOf([
        TaskDoneEntry(DateTime(2026, 12, 1, 9, 1), '预约立德 309'),
        _turn(DateTime(2026, 12, 1, 9), '约立德的研讨间', '约哪个时段？'),
        _turn(DateTime(2026, 12, 1, 9, 2), '14:00', '好', asked: '约哪个时段？'),
      ], replies: const [ReplyTurn(), ReplyTurn()]).forEach(log.add);
      final text = checkRecordOf(log).text;
      expect(text.indexOf('约立德的研讨间'), lessThan(text.indexOf('预约立德 309')));
      expect(text.indexOf('预约立德 309'), lessThan(text.indexOf('【用户回答')));
      expect([for (final w in log.of(wordsView)) w.question], [null, '约哪个时段？']);
    });

    test('重开时新编号跳过旧历史里出现过的（转义过的也算）', () {
      final refs = RefTable()..skipPast(r'{"items":[{"ref":"m_3"}],"note":"见\nr_5"}');
      expect(refs.put('m', 'x', 1), 'm_4');
      expect(refs.put('r', 'y', 1), 'r_6');
      expect(refs.put('c', 'z', 1), 'c_1');
    });
  });

  group('主对话', () {
    late ProviderContainer container;
    late ScriptedModel model;
    late MemoryChatStore store;
    late MemoryPrefs prefs;

    ProviderContainer make(ScriptedModel m, {FakeData? data}) {
      model = m;
      final c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          assistantConfigProvider.overrideWith(_Ready.new),
          chatModelFactoryProvider.overrideWithValue((_) => m),
          siteDirectoryProvider.overrideWith((ref) async => testDirectory),
          assistantDataProvider.overrideWithValue((_) => data ?? FakeData(level: () async => StudyLevel.undergraduate)),
          chatStoreProvider.overrideWithValue(store),
          preferencesProvider.overrideWithValue(prefs),
          authLogProvider.overrideWithValue(MemoryAuthLog()),
          hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          authSettingsProvider.overrideWith(FixedAuthSettings.new),
          checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
          assistantClockProvider.overrideWithValue(() => DateTime(2026, 12, 2, 12)),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      store = MemoryChatStore();
      prefs = MemoryPrefs();
    });

    Future<void> say(String text) async {
      container.read(assistantChatProvider.notifier).send(text, features: const {}, mainCampus: '中关村', l10n: _zh);
      await Future<void>.delayed(Duration.zero);
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // 写入是不等的：让它落下。
      await Future<void>.delayed(Duration.zero);
    }

    test('每问记下：发给模型的消息与这一问（原话、回答、过程行）；重开以后接着发、告诉模型旧编号失效', () async {
      container = make(ScriptedModel([
        [calls([('c1', 'memory_search', {'query': '图书馆'})])],
        [const TextDelta('没有记下的偏好。'), done],
        [const TextDelta('好的。'), done],
      ]));
      await say('我常去哪');
      final id = container.read(assistantChatProvider.notifier).conversation!;
      final log = await store.log(id);
      final turn = log.whereType<ChatTurnEntry>().single;
      expect(turn.question, '我常去哪');
      expect(turn.answer, '没有记下的偏好。');
      expect(turn.headline, isNotNull);
      expect(turn.steps, hasLength(1));
      final before = container.read(assistantChatProvider).history;
      expect(chatHistory(log).map((m) => m.content), before.map((m) => m.content));

      final notifier = container.read(assistantChatProvider.notifier)..reset();
      await notifier.openChat(id, l10n: _zh, mainCampus: '中关村');
      final turns = container.read(assistantChatProvider).turns;
      expect(turns.first, isA<UserTurn>());
      // 记着当时完整样子的：还原成一问普通的回答，过程照旧。
      final restored = turns.last as ReplyTurn;
      expect(restored.text, '没有记下的偏好。');
      expect(restored.steps.single.topic, isA<MemorySearchTopic>());
      expect(restored.status, ReplyStatus.done);
      await say('谢谢');
      final sent = model.requests.last;
      expect(sent.skip(1).take(before.length).map((m) => m.content), before.map((m) => m.content));
      expect(sent.last.content, contains('之前各问里的编号已失效'));
      expect((await store.log(id)).whereType<ChatTurnEntry>(), hasLength(2));
    });

    test('重开后与当时一样：思考、调工具前的话、过程、回答原文、组件引用的数据与结果卡都照原样', () async {
      container = make(ScriptedModel([
        [
          const ReasoningDelta('用户问余额。'),
          const TextDelta('我先查一下校园卡。'),
          calls([('c1', 'card_overview', {'include': ['balance']})]),
        ],
        [const ReasoningDelta('查到了。'), const TextDelta('余额如下。\n<compare title="校园卡" refs="bal_1"/>\n够用一阵。'), done],
      ]), data: FakeData(
        level: () async => StudyLevel.undergraduate,
        account: () async => CardAccount(balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: ''),
        trades: () async => const [],
      ));
      await say('校园卡还剩多少');
      final live = container.read(assistantChatProvider).turns.last as ReplyTurn;
      final notifier = container.read(assistantChatProvider.notifier);
      final id = notifier.conversation!;
      notifier.reset();
      await notifier.openChat(id, l10n: _zh, mainCampus: '中关村');
      final restored = container.read(assistantChatProvider).turns.last as ReplyTurn;
      expect(restored.text, live.text);
      expect(restored.text, contains('<compare'));
      expect([for (final i in restored.trace) i.runtimeType], [for (final i in live.trace) i.runtimeType]);
      expect([for (final t in restored.trace.whereType<ThoughtItem>()) t.text], [for (final t in live.trace.whereType<ThoughtItem>()) t.text]);
      expect(restored.trace.whereType<NoteItem>().single.text, '我先查一下校园卡。');
      expect(restored.steps.single.topic, isA<CardTopic>());
      expect(restored.steps.single.run?.output?.counts, live.steps.single.run?.output?.counts);
      expect(live.items.keys, ['bal_1']);
      expect(restored.items.keys, live.items.keys);
      expect((restored.items['bal_1'] as BalanceItem).cents, (live.items['bal_1'] as BalanceItem).cents);
      expect(restored.cards.map((c) => c.runtimeType), live.cards.map((c) => c.runtimeType));
      expect(restored.elapsed, live.elapsed);
      // 重开以后不再给重试：那一次的参数与编号都已失效。
      expect(restored.steps.single.retryable, isFalse);
    });

    test('连接断了重发：断之前那半句不留在回答里，也不进记录', () async {
      container = make(ScriptedModel([
        [const TextDelta('余额 ¥86.40。'), done],
      ])..cutAt[0] = const LlmError('cut', code: LlmError.streamCut));
      await say('余额');
      expect((container.read(assistantChatProvider).turns.last as ReplyTurn).text, '余额 ¥86.40。');
      final id = container.read(assistantChatProvider.notifier).conversation!;
      expect((await store.log(id)).whereType<ChatTurnEntry>().single.answer, '余额 ¥86.40。');
    });

    test('关掉「保存对话记录」：这段对话什么都不记', () async {
      await prefs.setBool(ChatHistoryKeys.save, false);
      container = make(ScriptedModel([
        [const TextDelta('好。'), done],
      ]));
      await say('你好');
      expect(await store.all(), isEmpty);
    });

    test('停在提问上的旧对话重开后还能答：这句话作为那次调用的结果发回去，核对记录记作回答', () async {
      container = make(ScriptedModel([
        [calls([('a1', 'ask_user', {'question': '哪个时段？', 'options': ['14:00', '16:00']})])],
        [const TextDelta('好。'), done],
      ]));
      await say('约研讨间');
      final notifier = container.read(assistantChatProvider.notifier);
      final id = notifier.conversation!;
      notifier.reset();
      await notifier.openChat(id, l10n: _zh, mainCampus: '中关村');
      final past = container.read(assistantChatProvider).turns.last as ReplyTurn;
      expect(past.ask?.callId, 'a1');
      expect(past.ask?.options, ['14:00', '16:00']);
      await say('14:00');
      final sent = model.requests.last;
      expect(sent.last.role, ChatRole.tool);
      expect(sent.last.toolCallId, 'a1');
      final turns = (await store.log(id)).whereType<ChatTurnEntry>().toList();
      expect(turns.last.asked, '哪个时段？');
      expect((container.read(assistantChatProvider).turns[1] as ReplyTurn).ask?.answered, isTrue);
    });

    test('旧对话里没按的待确认卡已过期；约下的还能撤销，撤销后重记那一问的卡', () async {
      Reservation? cancelled;
      final reservation = Reservation(
        site: librarySite,
        id: 'r1',
        roomName: '立德 309',
        date: DateTime(2026, 12, 4),
        from: const Duration(hours: 19),
        to: const Duration(hours: 21),
        status: 0,
        statusText: '',
        signText: '',
      );
      container = make(
        ScriptedModel(const []),
        data: FakeData(
          level: () async => StudyLevel.undergraduate,
          reservationList: () async => [reservation],
          onCancelReservation: (r) async => cancelled = r,
        ),
      );
      final at = DateTime(2026, 12, 1, 9);
      await store.append(
        'x',
        _turn(at, '约研讨间并挂失', '请确认。', cards: [
          (
            record: BookedRecord(place: '立德 309', date: DateTime(2026, 12, 4), from: const Duration(hours: 19), to: const Duration(hours: 21), people: 3, reservationId: 'r1'),
            outcome: null,
          ),
          (
            record: BookedRecord(place: '立德 310', date: DateTime(2026, 11, 20), from: const Duration(hours: 19), to: const Duration(hours: 21), people: 3, reservationId: 'r0'),
            outcome: null,
          ),
          (record: const ConfirmRecord(tool: 'card_loss', intent: '挂失校园卡', title: '挂失校园卡', lines: []), outcome: null),
        ]),
      );
      final notifier = container.read(assistantChatProvider.notifier);
      await notifier.openChat('x', l10n: _zh, mainCampus: '中关村');
      final past = container.read(assistantChatProvider).turns.last as ReplyTurn;
      final result = (past.cards.first as ActionResultCard).result;
      final confirm = (past.cards.last as TaskConfirmCard).confirm;
      expect(confirm.state, TaskConfirmState.expired);
      expect(result.canUndo, isTrue);
      // 时段已经过了的撤不了。
      expect((past.cards[1] as ActionResultCard).result.canUndo, isFalse);

      await result.undoIt();
      await Future<void>.delayed(Duration.zero);
      expect(cancelled?.id, 'r1');
      // 重开后还没问就按了：办成的一步照样记下，之后的核对知道已经办过。
      expect((await store.log('x')).whereType<TaskDoneEntry>().single.intent, contains('立德 309'));
      final last = (await store.log('x')).last as ChatCardsEntry;
      expect(last.of, at);
      expect(last.cards.first.outcome, CardOutcome.undone);
      expect(last.cards.last.record, isA<ConfirmRecord>());
      expect((await store.all()).single.result, ChatResult.pending);

      // 只有文字的旧记录再重开，过程后面也有撤销的这一步。
      List<CardActionKind> acted() => [
            for (final i in (container.read(assistantChatProvider).turns.last as ReplyTurn).trace)
              if (i is ActionItem) i.kind,
          ];
      final live = acted();
      expect(live, hasLength(1));
      notifier.reset();
      await notifier.openChat('x', l10n: _zh, mainCampus: '中关村');
      expect(acted(), live);
    });

    test('照原样重开的一问：约下的换成能撤销的卡，摆在回答里原来的位置；撤销后重记，再重开过程后面有这一步', () async {
      Reservation? cancelled;
      final reservation = Reservation(
        site: librarySite,
        id: 'r1',
        roomName: '立德 309',
        date: DateTime(2026, 12, 4),
        from: const Duration(hours: 19),
        to: const Duration(hours: 21),
        status: 0,
        statusText: '',
        signText: '',
      );
      container = make(
        ScriptedModel(const []),
        data: FakeData(
          level: () async => StudyLevel.undergraduate,
          reservationList: () async => [reservation],
          onCancelReservation: (r) async => cancelled = r,
        ),
      );
      final at = DateTime(2026, 12, 1, 9);
      await store.append(
        'y',
        ChatTurnEntry(
          at,
          question: '约立德 309',
          answer: '已约好。',
          steps: const ['预约立德 309'],
          status: ChatTurnStatus.done,
          cards: [
            (
              record: BookedRecord(place: '立德 309', date: DateTime(2026, 12, 4), from: const Duration(hours: 19), to: const Duration(hours: 21), people: 3, reservationId: 'r1'),
              outcome: null,
            ),
          ],
          groups: const [1],
          reply: const {
            'v': 1,
            'text': '已约好。\n<group refs="bk_1"/>',
            'status': 'done',
            'trace': [
              {
                't': 'step',
                'call': {'id': 'c1', 'name': 'space_book', 'arguments': '{}'},
                'topic': {'k': 'spaceBook', 'place': '立德 309'},
                'run': {
                  'output': {
                    'items': {
                      'bk_1': {'type': 'card', 'card': 0},
                    },
                    'cards': [
                      {'card': 0},
                    ],
                  },
                },
              },
            ],
          },
        ),
      );
      final notifier = container.read(assistantChatProvider.notifier);
      await notifier.openChat('y', l10n: _zh, mainCampus: '中关村');
      final reply = container.read(assistantChatProvider).turns.last as ReplyTurn;
      final card = (reply.items['bk_1'] as CardItem).card as ActionResultCard;
      expect(identical(card, reply.cards.single), isTrue);
      expect(card.result.canUndo, isTrue);
      await card.result.undoIt();
      await Future<void>.delayed(Duration.zero);
      expect(cancelled?.id, 'r1');
      final last = (await store.log('y')).last as ChatCardsEntry;
      expect(last.cards.single.outcome, CardOutcome.undone);
      expect(last.groups, [1]);
      expect(last.acted, [CardActionKind.undoAction.name]);

      notifier.reset();
      await notifier.openChat('y', l10n: _zh, mainCampus: '中关村');
      final again = container.read(assistantChatProvider).turns.last as ReplyTurn;
      expect(again.trace.whereType<ActionItem>().single.kind, CardActionKind.undoAction);
      expect(((again.items['bk_1'] as CardItem).card as ActionResultCard).result.state, ActionResultState.undone);
    });

    test('迁来的只有文字的对话：重开接着问后再重开，前面拼出来的历史还在', () async {
      container = make(ScriptedModel([
        [const TextDelta('已取消。'), done],
      ]));
      await store.append('m', _turn(DateTime(2026, 12, 1, 9), '约 B301', '已约好 B301 14:00'));
      final notifier = container.read(assistantChatProvider.notifier);
      await notifier.openChat('m', l10n: _zh, mainCampus: '中关村');
      await say('取消吧');
      final history = chatHistory(await store.log('m'));
      expect(history.first.content, '约 B301');
      expect(history[1].content, '已约好 B301 14:00');
      expect(history.last.content, '已取消。');
      notifier.reset();
      await notifier.openChat('m', l10n: _zh, mainCampus: '中关村');
      expect(container.read(assistantChatProvider).history.first.content, '约 B301');
      // 存拼出来的历史用最后一问的时刻，不挪它在列表上的位置。
      expect((await store.log('m')).whereType<TaskCompactedEntry>().single.at, DateTime(2026, 12, 1, 9));
    });

    test('重开还没读完记录时用户已经问了一句：不再换成旧对话', () async {
      container = make(ScriptedModel([
        [const TextDelta('好。'), done],
      ]));
      await store.append('old', _turn(DateTime(2026, 12, 1, 9), '旧的一问', '旧的回答'));
      final notifier = container.read(assistantChatProvider.notifier);
      final opening = notifier.openChat('old', l10n: _zh, mainCampus: '中关村');
      notifier.send('新的一问', features: const {}, mainCampus: '中关村', l10n: _zh);
      await opening;
      expect(notifier.conversation, isNot('old'));
      expect(container.read(assistantChatProvider).turns.where((t) => t is ReplyTurn && t.restored != null), isEmpty);
      expect((container.read(assistantChatProvider).turns.first as UserTurn).text, '新的一问');
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });

    test('答到一半换了对话：这一问按停下记下，重开后接着问，发出的消息完整', () async {
      final m = ScriptedModel([
        [calls([('c1', 'memory_search', {'query': '图书馆'})])],
        [const TextDelta('正在整理'), done],
        [const TextDelta('好的。'), done],
      ])..hold = Completer<void>();
      container = make(m);
      final notifier = container.read(assistantChatProvider.notifier);
      notifier.send('我常去哪', features: const {}, mainCampus: '中关村', l10n: _zh);
      while (model.requests.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final id = notifier.conversation!;
      notifier.reset();
      await Future<void>.delayed(Duration.zero);
      final turn = (await store.log(id)).whereType<ChatTurnEntry>().single;
      expect(turn.status, ChatTurnStatus.stopped);
      expect(turn.question, '我常去哪');
      expect((await store.all()).single.id, id);

      model.hold = null;
      await notifier.openChat(id, l10n: _zh, mainCampus: '中关村');
      await say('再说一遍');
      final sent = model.requests.last;
      // 每个工具调用后面都有它的结果。
      final answered = {for (final msg in sent) if (msg.role == ChatRole.tool) msg.toolCallId};
      for (final msg in sent) {
        for (final call in msg.toolCalls) {
          expect(answered, contains(call.id));
        }
      }
      expect(sent.last.content, endsWith('<user_message>\n再说一遍\n</user_message>'));
    });

    test('刚问完、还没发出去就换了对话：那一问不进新的这段', () async {
      container = make(ScriptedModel([
        [const TextDelta('好。'), done],
      ]));
      final notifier = container.read(assistantChatProvider.notifier);
      notifier.send('旧的一问', features: const {}, mainCampus: '中关村', l10n: _zh);
      notifier.reset();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(container.read(assistantChatProvider).turns, isEmpty);
      expect(container.read(assistantChatProvider).history, isEmpty);
      expect(model.requests, isEmpty);
      await say('新的一问');
      expect(model.requests.single.map((m) => m.content).join(), isNot(contains('旧的一问')));
    });

    test('删掉开着的那段：换成新对话', () async {
      container = make(ScriptedModel([
        [const TextDelta('好。'), done],
      ]));
      await say('你好');
      final notifier = container.read(assistantChatProvider.notifier);
      await notifier.deleteChat(notifier.conversation!);
      expect(container.read(assistantChatProvider).turns, isEmpty);
      expect(await store.all(), isEmpty);
    });
  });
}
