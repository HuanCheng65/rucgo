import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/mail_draft.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/state/assistant_models.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/state/chat_log.dart';
import 'package:rucgo/state/chat_log_writer.dart';

final _at = DateTime(2026, 12, 2, 12);
DateTime _after(int seconds) => _at.add(Duration(seconds: seconds));

ToolCalled _call(int s, String id) => ToolCalled(
      _after(s),
      ToolCall(id: id, name: 'card_overview', arguments: '{}'),
      const ArchivedTopic('余额'),
      retryable: true,
    );

ChatLog _logOf(List<ChatEvent> events) {
  final log = ChatLog();
  events.forEach(log.add);
  return log;
}

void main() {
  final failedOnce = <ChatEvent>[
    QuestionSent(_at, '余额'),
    QuestionPosted(_at, ChatMessage.user('余额')),
    ThoughtRecorded(_after(1), ThoughtItem(text: '想', started: _at, elapsed: const Duration(seconds: 1))),
    NoteRecorded(_after(1), '我先查一下。'),
    _call(1, 'c1'),
    ToolReturned(_after(2), 'c1', const ToolRun(content: '', error: '断了')),
    TurnEnded(_after(3), ReplyStatus.done, text: '没取到。'),
  ];

  test('先算过再接着记，与记完一次算出来的一样', () {
    final stepwise = ChatLog();
    for (final e in failedOnce) {
      stepwise.add(e);
      stepwise.of(turnsView);
      stepwise.of(historyView);
    }
    final reply = stepwise.of(turnsView).last as ReplyTurn;
    final whole = _logOf(failedOnce).of(turnsView).last as ReplyTurn;
    expect([for (final i in reply.trace) i.runtimeType], [ThoughtItem, NoteItem, StepView]);
    expect([for (final i in whole.trace) i.runtimeType], [for (final i in reply.trace) i.runtimeType]);
    expect((whole.text, whole.status, whole.elapsed), (reply.text, reply.status, reply.elapsed));
    expect(reply.elapsed, const Duration(seconds: 3));
  });

  test('重试改的是当时那一问：后来的一问里有同样编号的步骤也不动', () {
    final log = _logOf([
      ...failedOnce,
      QuestionSent(_after(10), '再查'),
      _call(11, 'c1'),
      ToolReturned(_after(12), 'c1', const ToolRun(content: '', error: '又断了')),
      TurnEnded(_after(13), ReplyStatus.done, text: '还是没有。'),
      ToolRetried(_after(20), 'c1', turn: 1),
    ]);
    StepView step(int turn) => (log.of(turnsView)[turn] as ReplyTurn).steps.single;
    expect((step(1).retrying, step(3).retrying), (true, false));
    log.add(ToolReturned(_after(21), 'c1', const ToolRun(content: '¥86.40'), turn: 1));
    expect((step(1).retrying, step(1).run!.content), (false, '¥86.40'));
    expect(step(3).run!.content, isEmpty);
  });

  test('压缩只换发给模型的历史，用户的原话与界面上的各问都还在', () {
    final log = _logOf([...failedOnce, HistoryReplaced(_after(4), [ChatMessage.user('摘要')])]);
    expect([for (final m in log.of(historyView)) m.content], ['摘要']);
    expect([for (final w in log.of(wordsView)) w.text], ['余额']);
    expect(log.of(turnsView), hasLength(2));
  });

  test('没告诉模型的事：随一问告诉了的去掉，这期间新添的留到下一问；没发出去的一问不算告诉过', () {
    final log = _logOf([
      ModelNoteAdded(_at, '撤销了预约'),
      QuestionSent(_at, '没发出去'),
      TurnEnded(_at, ReplyStatus.failed, error: '设置不全'),
    ]);
    expect(log.of(pendingNotesView), ['撤销了预约']);
    log
      ..add(ModelNoteAdded(_at, '重试取到了'))
      ..add(QuestionPosted(_at, ChatMessage.user('再问'), reported: 1));
    expect(log.of(pendingNotesView), ['重试取到了']);
  });

  test('停下的一问：没回来的步骤拿掉，说到一半的话留着', () {
    final log = _logOf([
      QuestionSent(_at, '余额'),
      _call(1, 'c1'),
      ToolReturned(_after(2), 'c1', const ToolRun(content: '')),
      _call(2, 'c2'),
      TurnEnded(_after(3), ReplyStatus.stopped, text: '正在'),
    ]);
    final reply = log.of(turnsView).last as ReplyTurn;
    expect([for (final s in reply.steps) s.id], ['c1']);
    expect(reply.text, '正在');
  });

  test('存着的记录换成事件：办成的一步排在那一问后面、下一问前面；自动任务的条目不收', () {
    ChatTurnEntry turn(DateTime at, String q) =>
        ChatTurnEntry(at, question: q, answer: '好', steps: const [], cards: const [], status: ChatTurnStatus.done);
    final events = eventsOf([
      TaskDoneEntry(_after(1), '预约立德 309'),
      TaskMessagesEntry(_after(2), [ChatMessage.user('约')]),
      turn(_at, '约'),
      turn(_after(60), '谢谢'),
    ], replies: const [ReplyTurn(), ReplyTurn()]);
    expect([for (final e in events) e.runtimeType], [MessagesCommitted, TurnRestored, IntentDone, TurnRestored]);
    expect(() => eventsOf([TaskAskEntry(_at, question: '', answer: '')], replies: const []), throwsStateError);
  });

  test('改过的邮件草稿重记卡片：过程里不添一步；这一问还没结束时等结束一起记', () {
    final draft = MailDraft(
      id: 'dr_1',
      account: 'a',
      to: const [MailPerson('li@example.com', '李老师')],
      subject: '请假',
      body: '周三请假',
      deliver: (_) async {},
    );
    final saved = <TaskLogEntry>[];
    final log = ChatLog();
    final writer = ChatLogWriter(kind: LoggedChat.assistant, append: saved.add, l10n: () => lookupL10n(const Locale('zh')));
    void add(ChatEvent e) {
      log.add(e);
      writer.write(log, e);
    }

    add(QuestionSent(_at, '写封请假邮件'));
    add(QuestionPosted(_at, ChatMessage.user('写封请假邮件')));
    add(_call(1, 'c1'));
    add(ToolReturned(_after(2), 'c1', ToolRun(content: '', output: ToolOutput(data: const {}, cards: [MailDraftCard(draft, 1)]))));
    add(CardRevised(_after(2), draft));
    expect(saved.whereType<ChatCardsEntry>(), isEmpty);
    add(TurnEnded(_after(3), ReplyStatus.done, text: '写好了。'));
    saved.clear();

    draft.subject = '周三请假';
    add(CardRevised(_after(9), draft));
    final entry = saved.single as ChatCardsEntry;
    expect((entry.cards.single.record as MailRecord).draft.subject, '周三请假');
    expect(entry.acted, isEmpty);
    expect((log.of(turnsView).last as ReplyTurn).trace.whereType<ActionItem>(), isEmpty);
  });
}
