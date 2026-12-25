/// 用工具对用户说话：参数边写边读，发完就停，忘了用时怎么补，改刚才那句，点表情，重开以后还在。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/speech.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/state/agenda_book.dart' show MemoryAgendaStore, agendaStoreProvider;
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';

import '../support/ally_chats.dart';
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
final _plugin = Provider((ref) => AllyPlugin(ref));

/// 会改本机数据的一步。
final _remember = calls([('w1', 'agenda_change', {
    'changes': [
      {'action': 'add_todo', 'title': '打成绩单', 'due': '2026-12-21 15:30'},
    ],
  })]);

void main() {
  setUpAll(() => initializeDateFormatting('zh'));

  test('没写完的参数：写到哪读到哪，半个转义先不读', () {
    final whole = jsonEncode({
      'options': ['a "message": "不是"', '}'],
      'nested': {'message': '也不是'},
      'message': '第一行\n说「好」"引号" \\ 👍',
      'last': true,
    });
    var before = '';
    for (var i = 0; i <= whole.length; i++) {
      final now = partialString(whole.substring(0, i), 'message') ?? '';
      expect(now, startsWith(before), reason: '第 $i 个字');
      before = now;
    }
    expect(before, '第一行\n说「好」"引号" \\ 👍');
    expect(partialString(r'{"message": "\ud83d', 'message'), '');
    expect(partialString(r'{"message": "\ud83d\udc4d!', 'message'), '👍!');
    expect(partialString('{"last": true', 'message'), isNull);
  });

  test('读完整的参数：空的不算一条，按钮最多 3 个', () {
    expect(SaidMessage.read('{"message": "  "}'), isNull);
    expect(SaidMessage.read('{"message": "好", "options": ["一", " ", 2, "二", "三", "四"]}')!.options, ['一', '二', '三']);
    expect(SaidMessage.read('坏的'), isNull);
  });

  late ProviderContainer container;
  late ScriptedModel model;
  late DateTime now;
  final store = <String, AllyChatStore>{};

  Future<void> make(List<List<ChatDelta>> replies, {bool again = false}) async {
    model = ScriptedModel(replies);
    if (!again) store['it'] = AllyChatStore();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        chatStoreProvider.overrideWithValue(store['it']!),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        assistantClockProvider.overrideWithValue(() => now = now.add(const Duration(milliseconds: 1))),
      ],
    );
    addTearDown(container.dispose);
    await container.read(pluginKernelProvider).install(container.read(_plugin));
  }

  setUp(() => now = DateTime(2026, 12, 21, 15));

  AssistantChat chat() => container.read(assistantChatProvider.notifier);
  List<ChatTurn> turns() => container.read(assistantChatProvider).turns;
  ReplyTurn reply() => turns().whereType<ReplyTurn>().last;
  List<String> said(ReplyTurn reply) => [for (final m in reply.messages) m.text];
  Future<void> until(bool Function() done) async {
    for (var i = 0; !done(); i++) {
      if (i > 600) fail('没等到');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> idle() async {
    await Future<void>.delayed(Duration.zero);
    await until(() => !container.read(assistantChatProvider).busy);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  void ask(String text) => chat().send(text, features: const {}, mainCampus: '中关村', l10n: _zh);
  Future<void> edit(String text) async {
    await chat().edit(text, features: const {}, mainCampus: '中关村', l10n: _zh);
    await idle();
  }

  /// 关掉再打开。
  Future<void> reopen(List<List<ChatDelta>> replies) async {
    final id = chat().conversation!;
    await make(replies, again: true);
    await chat().openChat(id, l10n: _zh, mainCampus: '中关村');
  }

  test('边写边显示；说完带 last 就停，不再请求', () async {
    await make([tells(['周五上午有两节课。', '下午空着。'])]);
    model
      ..holdWhen = ((d) => d is ToolCallWriting)
      ..hold = Completer<void>();
    ask('周五有什么课');
    await until(() => turns().whereType<ReplyTurn>().lastOrNull?.said.isNotEmpty ?? false);
    expect(reply().said.single.open, isTrue);
    expect('周五上午有两节课。', startsWith(reply().said.single.text));
    model.hold!.complete();
    model.hold = null;
    await idle();
    expect(said(reply()), ['周五上午有两节课。', '下午空着。']);
    expect(model.requests, hasLength(1));
    expect(reply().steps, isEmpty, reason: '说话不算过程里的一步');

    await reopen([tells(['有。'])]);
    expect(said(reply()), ['周五上午有两节课。', '下午空着。']);
    ask('晚上呢');
    await idle();
    expect(model.requests.single.expand((m) => m.toolCalls).map((c) => c.name), ['tell_user', 'tell_user']);
  });

  test('忘了用工具：直接写的字算一条；已经说过又写的收进过程，中间查过东西的照样算', () async {
    await make([
      [const TextDelta('上午有两节课。'), done],
      tells(['有一场讲座。'], last: false),
      [const TextDelta('已告诉用户。'), done],
      tells(['我看一下。'], last: false),
      [calls([('d1', 'day_overview', const {})])],
      [const TextDelta('今天没有课。'), done],
    ]);
    ask('一');
    await idle();
    expect(said(reply()), ['上午有两节课。']);
    ask('二');
    await idle();
    expect(said(reply()), ['有一场讲座。']);
    ask('三');
    await idle();
    expect(said(reply()), ['我看一下。', '今天没有课。']);
  });

  test('写到一半按停止：显示出来的留着，历史里也有这一截和结果', () async {
    await make([tells(['周五上午有两节课，下午空着，晚上有一场讲座。']), tells(['好。'])]);
    model
      ..holdWhen = ((d) => d is ToolCallWriting)
      ..hold = Completer<void>();
    ask('周五有什么安排');
    await until(() => turns().whereType<ReplyTurn>().lastOrNull?.said.isNotEmpty ?? false);
    final shown = reply().said.single.text;
    chat().stop();
    await idle();
    model.hold = null;
    expect(said(reply()), [shown]);
    ask('接着说');
    await idle();
    final request = model.requests.last;
    final cut = request.indexWhere((m) => m.toolCalls.isNotEmpty);
    expect((jsonDecode(request[cut].toolCalls.single.arguments) as Map)['message'], shown);
    expect(request[cut + 1].role, ChatRole.tool);
    expect(request[cut + 1].content, contains('只发出了这一部分'));
  });

  group('改刚才那句', () {
    test('没办过事：退回去重新回答，模型看不到原来那一句，重开也没有', () async {
      await make([tells(['在三楼。']), tells(['周一 10:00。']), tells(['周二 14:00。'])]);
      ask('研讨室在几楼');
      await idle();
      ask('下周一第一节课几点');
      await idle();
      await edit('下周二第一节课几点');
      void check() {
        expect([for (final t in turns().whereType<UserTurn>()) (t.text, t.edited)], [('研讨室在几楼', false), ('下周二第一节课几点', false)]);
        expect([for (final t in turns().whereType<ReplyTurn>()) said(t).single], ['在三楼。', '周二 14:00。']);
      }

      check();
      final request = [for (final m in model.requests.last) m.content].join('\n');
      expect(request, allOf(contains('研讨室在几楼'), contains('下周二第一节课几点'), isNot(contains('下周一第一节课几点')), isNot(contains('用户把前面'))));
      // 前一句的开头资料没有因此重说或漏说。
      expect(model.requests.last.take(model.requests[1].length - 1).map((m) => m.content), model.requests[1].take(model.requests[1].length - 1).map((m) => m.content));
      await reopen([]);
      check();
    });

    test('改第一句：开头资料照样带着', () async {
      await make([tells(['一。']), tells(['二。'])]);
      ask('甲');
      await idle();
      await edit('乙');
      final [first, second] = model.requests;
      expect(second, hasLength(first.length));
      expect(second.last.content.replaceAll('乙', '甲').length, first.last.content.length);
    });

    test('还在回答：先停下，再照改过的回答', () async {
      await make([tells(['周一 10:00。']), tells(['周二 14:00。'])]);
      model
        ..holdWhen = ((d) => d is ToolCallWriting && model.requests.length == 1)
        ..hold = Completer<void>();
      ask('下周一第一节课几点');
      await until(() => model.requests.isNotEmpty);
      await edit('下周二第一节课几点');
      expect([for (final t in turns()) t is UserTurn ? t.text : said(t as ReplyTurn).single], ['下周二第一节课几点', '周二 14:00。']);
    });

    test('办过事：原来的留着，标「已编辑」，告诉模型改成了什么；重开一样', () async {
      await make([
        [_remember],
        tells(['记下了。']),
        tells(['已改到四点半。']),
      ]);
      ask('三点半提醒我打成绩单');
      await idle();
      expect(reply().steps.single.run?.error, isNull);
      await edit('四点半提醒我打成绩单');
      void check() {
        final user = turns().whereType<UserTurn>().single;
        expect((user.text, user.edited), ('四点半提醒我打成绩单', true));
        expect([for (final t in turns().whereType<ReplyTurn>()) said(t).single], ['记下了。', '已改到四点半。']);
      }

      check();
      expect(model.requests.last.last.content, allOf(contains('四点半提醒我打成绩单'), contains('用户把前面的「三点半提醒我打成绩单」那条改成了下面这样')));
      await reopen([]);
      check();
    });

    test('没有改字：什么都不做', () async {
      await make([tells(['一。'])]);
      ask('甲');
      await idle();
      await edit(' 甲 ');
      expect(model.requests, hasLength(1));
      expect(said(reply()), ['一。']);
    });
  });

  test('点表情：下一句带给模型，取消的不带；重开还在', () async {
    await make([tells(['好，15:00 提醒你。', '要带学生证。']), tells(['嗯。'])]);
    ask('三点提醒我');
    await idle();
    final first = reply();
    chat().react(first, 0, '👍');
    chat().react(reply(), 1, '❤️');
    chat().react(reply(), 1, '❤️');
    expect(reply().reactions, {0: '👍'});
    expect(model.requests, hasLength(1), reason: '点表情不叫 Remi');
    ask('还有吗');
    await idle();
    final sent = model.requests.last.last.content;
    expect(sent, allOf(contains('点了 👍：「好，15:00 提醒你。」'), contains('点表情不代表同意办理'), isNot(contains('❤️'))));
    await reopen([]);
    expect(turns().whereType<ReplyTurn>().first.reactions, {0: '👍'});
  });
}
