/// 对话里的事件写进文件：主对话写进对话记录，任务对话写进任务记录（后台与前台都接着它）。
/// 文件的格式没有随事件变（见 `task_log.dart`），以前存的与现在存的是同一种。
library;

import 'dart:typed_data';

import '../agent/chat.dart';
import '../agent/citations.dart';
import '../agent/tasks/task_log.dart';
import '../l10n/l10n.dart';
import '../ui/assistant/assistant_labels.dart' show stepDone;
import '../ui/assistant/step_trace.dart' show traceHeadline;
import 'assistant_models.dart';
import 'chat_log.dart';
import 'reply_archive.dart';

/// 哪一种对话：发给模型的消息都一样记，界面上的样子各记各的。
enum LoggedChat {
  /// 主对话：一问结束时连同过程、卡片一起记。
  assistant,

  /// 任务对话：一问只记问答的文字；办成的一步、卡片上按下的由授权关与卡片自己记。
  task,

  /// 只记发给模型的消息：自动任务在后台醒的一次（样子由 `TaskRunner` 记）、制作页（各项
  /// 由 `BuildJob` 记）。
  messagesOnly,
}

class ChatLogWriter {
  ChatLogWriter({required this.kind, required this.append, this.putFile = _noFiles, this.l10n = _noL10n});

  final LoggedChat kind;

  static void _noFiles(String name, Uint8List bytes) => throw StateError('只有主对话附带文件');
  static L10n _noL10n() => throw StateError('只有主对话要写过程行的字');

  final void Function(TaskLogEntry entry) append;

  /// 回答里放过的图，另存成对话附带的文件。
  final void Function(String name, Uint8List bytes) putFile;

  /// 过程行、卡片用的界面语言：主对话的记录里存的是写好的文字。
  final L10n Function() l10n;

  /// 这一问发出的那条消息，随第一批定下来的回复一起记下：在那之前出错或停下，记录停在
  /// 上次的回复上，不留一条没有回复的用户消息（与下一条相连，DeepSeek 的推理模型报
  /// 400）。
  List<ChatMessage> _unsaved = const [];

  /// 这一问。
  QuestionSent? _question;

  /// 写下 [event]。[log] 里已经有它了。
  void write(ChatLog log, ChatEvent event) {
    switch (event) {
      case QuestionSent():
        _question = event;
      case QuestionPosted(:final at, :final message, :final before, :final after, :final answers):
        // 回答一个问题的那条（ask_user 的结果）当场记下：没有它，那次调用悬着，之后每次
        // 请求都被拒。新起的一问才等回复一起记。
        if (answers != null) {
          append(TaskMessagesEntry(at, [...before, message, ...after]));
        } else {
          _unsaved = [...before, message, ...after];
        }
      case MessagesCommitted(:final at, :final messages):
        for (final m in [..._unsaved, ...messages]) {
          append(TaskMessagesEntry(at, [m]));
        }
        _unsaved = const [];
      case HistoryReplaced(:final at, :final messages):
        append(TaskCompactedEntry(at, messages));
        _unsaved = const [];
      case QuestionRewound(:final at, :final history):
        append(ChatRewoundEntry(at));
        append(TaskCompactedEntry(at, history));
        _unsaved = const [];
      case MessageReacted(:final entry):
        append(entry);
      case IntentDone(:final at, :final intent):
        if (kind == LoggedChat.assistant) append(TaskDoneEntry(at, intent));
      case TurnEnded(:final at, :final status):
        ReplyTurn reply() => log.of(turnsView).last as ReplyTurn;
        switch (kind) {
          case LoggedChat.assistant:
            _turn(reply());
          case LoggedChat.task when status == ReplyStatus.done:
            // 停在问题上的这一问也记：以后翻得到用户当时要办的事。
            append(TaskAskEntry(
              at,
              question: _question!.question,
              files: _question!.sent?.files ?? const [],
              answer: stripCites(reply().answer).trim(),
            ));
          case LoggedChat.task || LoggedChat.messagesOnly:
            break;
        }
      case CardPressed(:final at, :final action):
        if (kind == LoggedChat.assistant) _cards(at, log.of(turnsView)[turnOfAction(log.of(turnsView), action)] as ReplyTurn);
      case CardRevised(:final at, :final action):
        final turn = log.of(turnsView)[turnOfAction(log.of(turnsView), action)];
        // 这一问还没结束：结束时会连同卡片一起记。
        if (kind == LoggedChat.assistant && turn is ReplyTurn && turn.status != ReplyStatus.running) _cards(at, turn);
      case PluginRecorded(:final at, :final plugin, kind: final event, :final data):
        append(PluginEntry(at, plugin: plugin, event: event, data: data));
      case MessagePosted(:final at, :final source, :final key, :final text, :final children, :final options, :final received, :final messages):
        if (kind == LoggedChat.assistant) {
          append(PostedEntry(
            at,
            source: source,
            key: key,
            text: text,
            children: children,
            options: options,
            received: received,
            messages: messages,
          ));
        }
      case WokenUp() ||
            MessageHeard() ||
            ThoughtRecorded() ||
            NoteRecorded() ||
            ToolCalled() ||
            ToolReturned() ||
            ToolRetried() ||
            UserAsked() ||
            ModelNoteAdded() ||
            PromptSet():
        // 过程随一问结束时一起记（见 [archiveReply]）；系统提示与工具重开时按那时装的重新
        // 组（App 可能更新过，旧的定义对不上现在的工具）。
        break;
      case TurnRestored() || TaskTurnsRestored():
        throw StateError('重开时换来的事件本来就在文件里');
    }
  }

  /// 还没等到回复的那条也记下：制作页的一轮在第一次回复前就断了，重开后「继续」要接得上
  /// 用户原来的要求。
  void flush(DateTime at) {
    if (_unsaved.isNotEmpty) append(TaskMessagesEntry(at, _unsaved));
    _unsaved = const [];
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
      files: _question!.sent?.files ?? const [],
      quoted: _question!.quoted,
      edits: _question!.edits,
      answer: stripCites(reply.answer).trim(),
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
    final grouped = [for (final (c, t) in reply.toolCards) c.snapshot(t)];
    return (cards: [for (final g in grouped) ...g], groups: [for (final g in grouped) g.length]);
  }
}
