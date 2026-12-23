/// 待处理：几封一起问、同一件事合在一起、与已经记下的比对。界面在 `mailbox_pages_test.dart`。
///
/// 最后一组拿编的邮件问真实的模型，平时跳过。跑法（地址、Key、模型换成自己的）：
///
///     RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=sk-... \
///     RUCGO_LLM_MODEL=deepseek-flash flutter test test/mail/mail_tasks_test.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/intake/recognize.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mail_tasks.dart';
import 'package:rucgo/state/mailbox.dart';
import 'package:rucgo/ui/mail/mail_task_kinds.dart';

import '../agent/scripted_model.dart';
import '../support/reminders.dart';
import '../voice/fake_voice.dart';
import 'fake_mail.dart';

class _Accounts extends MailAccountsNotifier {
  @override
  Future<List<MailAccount>> build() async => const [rucMail];
}

class _Config extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );
}

typedef _World = ({ProviderContainer container, Future<void> Function(List<MailMessage> mails) scan});

Future<_World> _world(ChatModel model, {MailStore? store}) async {
  final client = FakeMailClient([]);
  final stored = MemoryPrefs();
  await stored.setString(MailboxKeys.prefs, const MailPrefs(todo: true).encode());
  final c = ProviderContainer(retry: (_, _) => null, overrides: [
    preferencesProvider.overrideWithValue(stored),
    secretStoreProvider.overrideWithValue(MemorySecrets()),
    agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
    handinStoreProvider.overrideWithValue(MemoryHandinStore()),
    assistantConfigProvider.overrideWith(_Config.new),
    chatModelFactoryProvider.overrideWithValue((_) => model),
    assistantClockProvider.overrideWithValue(() => mailNow),
    mailAccountsProvider.overrideWith(_Accounts.new),
    mailDeskProvider.overrideWith((ref) => deskOf(client, const [rucMail])),
    if (store != null) mailStoreProvider.overrideWithValue(store),
  ]);
  addTearDown(c.dispose);
  c.listen(mailTaskViewsProvider, (_, _) {});
  await c.read(mailAccountsProvider.future);
  await (c.read(agendaBookProvider.future), c.read(handinBookProvider.future), c.read(mailTasksProvider.future)).wait;
  return (
    container: c,
    scan: (List<MailMessage> mails) async {
      client.arrived.addAll(mails);
      await c.read(mailTasksProvider.notifier).scan([for (final m in client.mails) m.summary], mailTaskSpecs, known: () => mailKnown(c));
    },
  );
}

List<MailTask> _tasks(ProviderContainer c) => c.read(mailTasksProvider).value!.tasks;
List<MailTaskView> _cards(ProviderContainer c) => c.read(mailTaskViewsProvider);

ScriptedModel _replies(List<List<Map<String, Object?>>> all) => ScriptedModel([
      for (final items in all) [TextDelta(jsonEncode({'items': items})), done],
    ]);

DateTime _at(int day, [int hour = 9]) => DateTime(2026, 12, day, hour);

void main() {
  test('读回复：指错的 same 当新的事，出自哪封说不清的不要', () {
    final found = parseLetters(
      jsonEncode({
        'items': [
          {'id': 'n1', 'mail': 1, 'same': 'm9', 'kind': 'todo', 'title': '甲'},
          {'id': 'n2', 'mail': '2', 'same': 'n1', 'kind': '别的', 'title': '乙', 'due': null},
          {'id': 'n3', 'mail': 3, 'same': 'n4', 'kind': 'todo', 'title': '丙'},
          {'id': 'n4', 'mail': 9, 'kind': 'todo', 'title': '丁'},
          {'id': 'm1', 'mail': 3, 'same': 'm1', 'kind': 'todo', 'title': '戊'},
        ],
      }),
      kinds: const ['todo', 'event'],
      courses: const [],
      letters: 3,
      known: {'m1'},
    );
    expect([for (final f in found) (f.letter, f.same, f.found.kind, f.found.title)], [
      (0, null, 'todo', '甲'),
      (1, 'n1', 'todo', '乙'),
      (2, null, 'todo', '丙'),
      (2, 'm1', 'todo', '戊'),
    ]);
    expect(found.first.found.values.json, isEmpty);
  });

  test('几封一起问；太长的分几次，后一次带着前一次认出的', () async {
    final model = _replies([
      [
        {'id': 'n1', 'mail': 1, 'same': null, 'kind': 'todo', 'title': '填表', 'due': '2026-12-30'},
      ],
      [
        {'id': 'n1', 'mail': 1, 'same': 'm1', 'kind': 'todo', 'title': '填表', 'due': '2026-12-29'},
      ],
    ]);
    final (:container, :scan) = await _world(model);
    await scan([
      mailOf(1, '通知', _at(18), ['长' * 9000]),
      mailOf(2, '提醒', _at(20), ['长' * 9000]),
    ]);
    expect(model.requests, hasLength(2));
    expect(model.requests.first.last.content, contains('通知'), reason: '旧的先问');
    expect(model.requests.last.last.content, contains('m1｜todo｜填表｜截止 2026-12-30'));
    final task = _tasks(container).single;
    expect(task.mails, hasLength(2));
    expect(task.found.values.text('due'), '2026-12-29');
    expect(task.changed, isFalse, reason: '还没加进待办，直接用新的时间');
  });

  test('前面不变的部分逐字一样，缓存才用得上', () async {
    final model = _replies([
      [
        {'id': 'n1', 'mail': 1, 'kind': 'todo', 'title': '甲', 'due': '2026-12-30'},
      ],
      [
        {'id': 'n1', 'mail': 1, 'kind': 'todo', 'title': '乙', 'due': '2026-12-31'},
      ],
      [],
    ]);
    final (container: _, :scan) = await _world(model);
    await scan([mailOf(1, '一', _at(18), ['一'])]);
    await scan([mailOf(2, '二', _at(19), ['二'])]);
    await scan([mailOf(3, '三', _at(20), ['三'])]);
    String head(int i) => model.requests[i].last.content.toString().split('\n</matters>').first;
    expect(model.requests[1].first.content, model.requests[2].first.content);
    expect(head(2), startsWith(head(1)));
  });

  test('一起问的回复写坏了：一封一封再问', () async {
    final model = ScriptedModel([
      [const TextDelta('没有'), done],
      [const TextDelta('{"items":[{"mail":1,"kind":"todo","title":"甲"}]}'), done],
      [const TextDelta('{"items":[]}'), done],
    ]);
    final (:container, :scan) = await _world(model);
    await scan([mailOf(1, '一', _at(18), ['一']), mailOf(2, '二', _at(19), ['二'])]);
    expect(model.requests, hasLength(3));
    expect(_tasks(container).single.found.title, '甲');
    expect(container.read(mailTasksProvider).value!.error, isNull);
  });

  test('来信之前用户已经记下的：不出卡片，改了时间才出', () async {
    final model = _replies([
      [
        {'id': 'n1', 'mail': 1, 'same': 'personal:1', 'kind': 'todo', 'title': '报名', 'due': '2026-12-30 23:59'},
      ],
      [
        {'id': 'n1', 'mail': 1, 'same': 'm1', 'kind': 'todo', 'title': '报名', 'due': '2026-12-28'},
      ],
    ]);
    final (:container, :scan) = await _world(model);
    final added = await container.read(agendaChangeProvider)([AddTodo('竞赛报名', due: TodoDue.day(DateTime(2026, 12, 30)))]);
    final id = added.book.todos.keys.single;
    model.script[0] = [
      TextDelta(jsonEncode({
        'items': [
          {'id': 'n1', 'mail': 1, 'same': id, 'kind': 'todo', 'title': '报名', 'due': '2026-12-30 23:59'},
        ],
      })),
      done,
    ];
    await scan([mailOf(1, '报名', _at(18), ['报名'])]);
    expect(model.requests.first.last.content, contains('$id｜todo｜竞赛报名｜截止 2026-12-30'));
    expect(_cards(container), isEmpty, reason: '同一天，只是多说了几点');
    await scan([mailOf(2, '报名提前', _at(20), ['提前'])]);
    final card = _cards(container).single;
    expect((card.updating, card.task.found.title, card.task.added), (true, '竞赛报名', id));
    await container.read(agendaChangeProvider)([CompleteTodo(id)]);
    expect(_cards(container), isEmpty, reason: '已经办完');
  });

  testWidgets('更新日程与材料：只改说到的，能撤销', (tester) async {
    final model = _replies([[]]);
    final (:container, :scan) = await _world(model);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const Scaffold(body: SizedBox(key: ValueKey('here'))),
      ),
    ));
    await tester.pumpAndSettle();
    final result = await container.read(agendaChangeProvider)([
      AddEvent(SingleEvent(title: '组会', place: '明德主楼 0512', start: _at(25, 14), end: _at(25, 16))),
    ]);
    final event = result.book.events.keys.single;
    final handin = await container.read(handinBookProvider.notifier).add((id) => Handin(
          id: id,
          title: '期末论文',
          need: const HandinNeed(),
          due: TodoDue.at(_at(31, 22)),
        ));
    model.script[0] = [
      TextDelta(jsonEncode({
        'items': [
          {'id': 'n1', 'mail': 1, 'same': event, 'kind': 'event', 'title': '组会', 'start': '2026-12-26 10:00'},
          {'id': 'n2', 'mail': 1, 'same': handin, 'kind': 'handin', 'title': '期末论文', 'due': '2026-12-30 12:00'},
        ],
      })),
      done,
    ];
    await scan([mailOf(1, '改期', _at(20), ['改期'])]);
    final cards = {for (final v in _cards(container)) v.task.found.kind: v};
    final l10n = await L10n.delegate.load(const Locale('zh'));
    expect(cards['event']!.action(l10n), '更新日程');
    expect(cards['handin']!.action(l10n), '更新截止');
    expect(cards['handin']!.before!(l10n), '12月31日 22:00');

    final context = tester.element(find.byKey(const ValueKey('here')));
    SingleEvent now() => container.read(agendaBookProvider).value!.events[event]!.single!;
    expect(await runMailTask(context, cards['event']!), isTrue);
    expect((now().start, now().end, now().place), (_at(26, 10), _at(26, 12), '明德主楼 0512'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(now().start, _at(25, 14));

    expect(await runMailTask(tester.element(find.byKey(const ValueKey('here'))), cards['handin']!), isFalse, reason: '还要去提交，卡片留着');
    expect(container.read(handinBookProvider).value!.handins[handin]!.due!.at, _at(30, 12));
    expect(_cards(container).firstWhere((v) => v.task.found.kind == 'handin').action(l10n), '去提交');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  test('移出的，来提醒也不再出现；存下来再读还是一样', () async {
    final store = MemoryMailStore();
    final (:container, :scan) = await _world(
        _replies([
          [
            {'id': 'n1', 'mail': 1, 'kind': 'todo', 'title': '甲', 'due': '2026-12-30', 'quote': '填表'},
          ],
          [
            {'id': 'n1', 'mail': 1, 'same': 'm1', 'kind': 'todo', 'title': '甲', 'due': '2026-12-29', 'quote': '提前'},
          ],
        ]),
        store: store);
    await scan([mailOf(1, '一', _at(18), ['一'])]);
    final tasks = container.read(mailTasksProvider.notifier);
    await tasks.change(_tasks(container).single.id, (t) => t.copyWith(done: true));
    await scan([mailOf(2, '二', _at(19), ['二'])]);
    expect(_cards(container), isEmpty);
    expect(_tasks(container).single.found.quote, '填表\n提前');
    final again = await _world(_replies([]), store: store);
    expect(jsonEncode([for (final t in _tasks(again.container)) t.toJson()]), jsonEncode([for (final t in _tasks(container)) t.toJson()]));
  });

  test('以前存下的：没处理的重新认，处理过的留着', () async {
    final a = mailOf(1, '一', _at(18), ['一']), b = mailOf(2, '二', _at(19), ['二']);
    Map<String, Object?> old(MailMessage m, {bool done = false}) => {
          'id': '${m.summary.key}#0',
          'mail': m.summary.toJson(),
          'kind': 'todo',
          'title': m.summary.subject,
          'values': <String, Object?>{},
          if (done) 'done': true,
        };
    final store = MemoryMailStore();
    await store.write('tasks', {
      'tasks': [old(a), old(b, done: true)],
      'seen': {for (final m in [a, b]) m.summary.key: m.summary.date.millisecondsSinceEpoch},
    });
    final model = _replies([[]]);
    final (:container, :scan) = await _world(model, store: store);
    expect([for (final t in _tasks(container)) (t.found.title, t.done)], [('二', true)]);
    await scan([a, b]);
    expect(model.requests.single.last.content, allOf(contains('subject="一"'), isNot(contains('subject="二"'))));
  });

  group('真实的模型', () {
    final env = Platform.environment;
    final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], name = env['RUCGO_LLM_MODEL'];
    final skip = [base, key, name].contains(null) ? '要给 RUCGO_LLM_BASE_URL、RUCGO_LLM_KEY、RUCGO_LLM_MODEL' : null;
    const forum = MailPerson('forum@example.org', 'Forum 2027 HotCRP');
    const office = MailPerson('office@example.edu.cn', '学院办公室');

    MailMessage first(int uid, String paper) => mailOf(uid, '[Forum 2027] Presenter information for $paper', _at(18), [
          'Dear authors,',
          'Congratulations again on your acceptance of $paper. Please complete the presenter information form by January 8, 2027: https://example.org/form',
        ], from: forum);

    final cases = <String, (List<List<MailMessage>>, void Function(List<MailTask>))>{
      '通知与提醒是一件，换了说法也是': (
        [
          [
            first(1, 'paper #28 "Fast Logs"'),
            mailOf(2, '[Forum 2027] Reminder: speaker details', _at(21), [
              'Dear authors,',
              'We have not received your speaker details for paper #28 yet. Please fill in the form as soon as possible.',
            ], from: forum),
          ],
        ],
        (tasks) {
          expect(tasks, hasLength(1));
          expect(tasks.single.mails, hasLength(2));
          expect(tasks.single.found.values.text('due'), startsWith('2027-01-08'));
        },
      ),
      '两篇论文各填一张表是两件': (
        [
          [first(1, 'paper #28 "Fast Logs"'), first(2, 'paper #41 "Tiny Caches"')],
        ],
        (tasks) => expect(tasks, hasLength(2)),
      ),
      '分两次来的改期：还是那件，截止换新的': (
        [
          [
            mailOf(1, '奖学金材料', _at(18), ['各位同学：', '请于 12月30日 前在系统内提交奖学金申请。'], from: office),
          ],
          [
            mailOf(2, '关于奖学金申请截止时间调整的通知', _at(21), ['各位同学：', '因系统维护，奖学金申请截止时间提前至 12月28日 17:00，其他要求不变。'], from: office),
          ],
        ],
        (tasks) {
          expect(tasks, hasLength(1));
          expect(tasks.single.found.values.text('due'), '2026-12-28 17:00');
        },
      ),
      '一组里混着不相干的：不漏、不串': (
        [
          [
            mailOf(1, '组会', _at(18), ['本周五 14:00 在明德主楼 0512 开组会，请准时参加。']),
            mailOf(2, '发票', _at(18, 10), ['你的电子发票已开具，无需操作。'], from: const MailPerson('bill@example.com', '示例商城')),
            first(3, 'paper #28 "Fast Logs"'),
            mailOf(4, '问卷', _at(19), ['请在 12月27日 前填写教学满意度问卷。'], from: office),
            mailOf(5, '面试', _at(20), ['请问你 12月29日 上午是否方便参加线上面试？请回信确认。'], from: const MailPerson('hr@example.com', '示例科技')),
            mailOf(6, '组会改期', _at(21), ['原定周五的组会改到周六 10:00，地点不变。']),
          ],
        ],
        (tasks) {
          expect(tasks, hasLength(4));
          final meeting = tasks.firstWhere((t) => t.found.kind == 'event');
          expect(meeting.mails.map((m) => m.uid), [1, 6]);
          expect(meeting.found.values.text('start'), '2026-12-26 10:00');
          expect({for (final t in tasks) t.mail.uid}, {3, 4, 5, 6});
        },
      ),
    };
    for (final MapEntry(key: title, value: (rounds, check)) in cases.entries) {
      test(title, () async {
        final model = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: name!));
        final (:container, :scan) = await _world(model);
        for (final mails in rounds) {
          await scan(mails);
        }
        expect(container.read(mailTasksProvider).value!.error, isNull);
        final tasks = _tasks(container);
        for (final t in tasks) {
          stdout.writeln('  ${jsonEncode(t.toJson()..remove('id'))}');
        }
        check(tasks);
      }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
    }
  });
}
