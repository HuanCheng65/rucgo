/// 对话里的事件写进文件：主对话写进对话记录，任务对话写进任务记录（后台与前台都接着它）。
/// 文件的格式没有随事件变（见 `task_log.dart`），以前存的与现在存的是同一种。
library;

import 'dart:typed_data';

import '../agent/chat.dart';
import '../agent/chat_cards.dart';
import '../agent/citations.dart';
import '../agent/tasks/task_log.dart';
import '../l10n/l10n.dart';
import '../ui/assistant/assistant_labels.dart' show stepDone;
import '../ui/assistant/step_trace.dart' show traceHeadline;
import 'assistant_models.dart';
import 'chat_log.dart';
import 'reply_archive.dart';

class ChatLogWriter {
  ChatLogWriter({required this.isTask, required this.append, required this.putFile, required this.l10n});

  /// 任务对话：一问只记问答的文字；办成的一步、卡片上按下的由授权关与卡片自己记。
  final bool isTask;

  final void Function(TaskLogEntry entry) append;

  /// 回答里放过的图，另存成对话附带的文件。
  final void Function(String name, Uint8List bytes) putFile;

  /// 过程行、卡片用的界面语言：主对话的记录里存的是写好的文字。
  final L10n Function() l10n;

  /// 这一问发出的那条消息，随第一批定下来的回复一起记下：在那之前出错或停下，记录停在
  /// 上次的回复上，不留一条没有回复的用户消息（与下一条相连，DeepSeek 的推理模型报
  /// 400）。
  ChatMessage? _unsaved;

  /// 这一问。
  QuestionSent? _question;

  /// 写下 [event]。[log] 里已经有它了。
  void write(ChatLog log, ChatEvent event) {
    switch (event) {
      case QuestionSent():
        _question = event;
      case QuestionPosted(:final at, :final message, :final answers):
        // 回答一个问题的那条（ask_user 的结果）当场记下：没有它，那次调用悬着，之后每次
        // 请求都被拒。新起的一问才等回复一起记。
        if (answers != null) {
          append(TaskMessagesEntry(at, [message]));
        } else {
          _unsaved = message;
        }
      case MessagesCommitted(:final at, :final messages):
        for (final m in [?_unsaved, ...messages]) {
          append(TaskMessagesEntry(at, [m]));
        }
        _unsaved = null;
      case HistoryReplaced(:final at, :final messages):
        append(TaskCompactedEntry(at, messages));
        _unsaved = null;
      case IntentDone(:final at, :final intent):
        if (!isTask) append(TaskDoneEntry(at, intent));
      case TurnEnded(:final at, :final status):
        final reply = log.of(turnsView).last as ReplyTurn;
        if (!isTask) {
          _turn(reply);
        } else if (status == ReplyStatus.done) {
          // 停在问题上的这一问也记：以后翻得到用户当时要办的事。
          append(TaskAskEntry(at, question: _question!.question, answer: stripCites(reply.text).trim()));
        }
      case CardPressed(:final at, :final action):
        if (!isTask) _cards(at, log.of(turnsView)[turnOfAction(log.of(turnsView), action)] as ReplyTurn);
      case ThoughtRecorded() ||
            NoteRecorded() ||
            ToolCalled() ||
            ToolReturned() ||
            ToolRetried() ||
            UserAsked() ||
            ModelNoteAdded():
        // 过程随一问结束时一起记（见 [archiveReply]）。
        break;
      case TurnRestored() || TaskTurnsRestored():
        throw StateError('重开时换来的事件本来就在文件里');
    }
  }

  /// 主对话的一问结束了（答完、停在提问上、停下或出错），连同过程行与卡片记下，列表上就
  /// 有了它。
  void _turn(ReplyTurn reply) {
    final l10n = this.l10n();
    final steps = [for (final s in reply.steps) if (s.run != null) s];
    final (:cards, :groups) = _snapshots(reply);
    // 先写图，再写引用它的那条：同一个存储按先后写。
    final archive = archiveReply(reply, l10n: l10n, cards: reply.cards, putImage: putFile);
    append(ChatTurnEntry(
      reply.started!,
      question: _question!.question,
      asked: _question!.asked,
      answer: stripCites(reply.text).trim(),
      headline: traceHeadline(l10n, steps),
      steps: [for (final s in steps) stepDone(l10n, s.topic)],
      cards: cards,
      groups: groups,
      reply: archive,
      status: switch (reply.status) {
        ReplyStatus.done => ChatTurnStatus.done,
        ReplyStatus.stopped => ChatTurnStatus.stopped,
        ReplyStatus.failed => ChatTurnStatus.failed,
        ReplyStatus.running => throw StateError('这一问还没结束'),
      },
      ask: switch (reply.ask) {
        AskView(:final question, :final options) => (question: question, options: options),
        null => null,
      },
    ));
  }

  /// 卡片变了，那一问的卡重记一遍。
  void _cards(DateTime at, ReplyTurn reply) {
    final (:cards, :groups) = switch (reply) {
      ReplyTurn(:final restored?, :final groups?) => (cards: restored, groups: groups),
      _ => _snapshots(reply),
    };
    append(ChatCardsEntry(
      at,
      of: reply.started!,
      cards: cards,
      groups: groups,
      acted: [for (final i in reply.trace) if (i is ActionItem) i.kind.name],
    ));
  }

  static ({List<CardSnapshot> cards, List<int> groups}) _snapshots(ReplyTurn reply) {
    final grouped = [for (final (c, t) in reply.toolCards) chatSnapshots([c], [t])];
    return (cards: [for (final g in grouped) ...g], groups: [for (final g in grouped) g.length]);
  }
}
