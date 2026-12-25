/// 对话循环走一步，记一件事：把 [AgentEvent] 换成日志里的事件。主对话、任务对话与后台的
/// 自动任务都用它，同一问在哪边跑，过程、回答怎么定下来都一样。
library;

import 'dart:convert';

import '../agent/agent_loop.dart';
import '../agent/chat.dart' show ChatMessage, ToolCall, ToolSpec;
import 'assistant_models.dart';
import 'chat_log.dart';

class ChatRecorder {
  ChatRecorder({required this.now, required this.onAdded});

  final DateTime Function() now;

  /// 日志里添了一件事（已经在里面了）。
  final void Function(ChatEvent event) onAdded;

  final log = ChatLog();

  /// 正在输出、还没定下来的部分。
  final _text = StringBuffer();
  final _thought = StringBuffer();
  DateTime? _thinkingSince;

  /// 正在写的几条给用户的消息，按调用的编号。
  final _saying = <String, AgentSaying>{};

  /// 界面上的各问，连同正在输出的那半句。
  List<ChatTurn> get turns => ReplyDraft(
        text: '$_text',
        thought: switch (_thinkingSince) {
          final since? => ThoughtItem(text: '$_thought', started: since),
          null => null,
        },
        saying: [..._saying.values],
      ).over(log.of(turnsView));

  void add(ChatEvent event) {
    log.add(event);
    onAdded(event);
  }

  /// 这一问发给模型的系统提示与工具定义；与上次一样就不再记。
  void prompt(ChatMessage system, List<ToolSpec> tools) {
    if (log.of(promptView) case final last? when _samePrompt(last, system, tools)) return;
    add(PromptSet(now(), system, tools));
  }

  static bool _samePrompt(PromptSet last, ChatMessage system, List<ToolSpec> tools) =>
      last.system.content == system.content &&
      jsonEncode([for (final t in last.tools) t.toJson()]) == jsonEncode([for (final t in tools) t.toJson()]);

  /// 循环走了一步。[retryable] 问一次调用没取到时能不能重试。
  void apply(AgentEvent event, {required bool Function(ToolCall call) retryable}) {
    switch (event) {
      case AgentReasoning(:final text):
        _thinkingSince ??= now();
        _thought.write(text);
      case AgentText(:final text):
        _text.write(text);
      case AgentSaying(:final callId):
        _saying[callId] = event;
      case AgentThoughtEnded():
        _closeThought();
      case AgentRetrying():
        // 连接断了，这一轮要重发：这一轮的话作废（之前几轮的话在调工具时已收进过程）。
        _closeThought();
        _text.clear();
        _saying.clear();
      case AgentRoundSkipped():
        _closeRound();
      case StepStarted(:final call, :final topic):
        // 这一轮先说了话再调工具：那段话排在这一步前面。同一轮里后面几步开始时已经没有
        // 正文，不会重复收。
        _closeRound();
        _saying.remove(call.id);
        add(ToolCalled(now(), call, topic, retryable: retryable(call)));
      case StepFinished(:final callId, :final run):
        add(ToolReturned(now(), callId, run));
      case AgentAsked(:final callId, :final question, :final options):
        _closeRound();
        add(UserAsked(now(), AskView(callId: callId, question: question, options: options)));
      case AgentCommitted(:final messages):
        add(MessagesCommitted(now(), messages));
      case AgentCompacted(:final history):
        add(HistoryReplaced(now(), history));
      case AgentFinished(:final stopped, :final limit):
        end(stopped ? ReplyStatus.stopped : ReplyStatus.done, limit: limit);
    }
  }

  /// 这一问结束。
  void end(ReplyStatus status, {Object? error, AgentLimit? limit}) {
    _closeThought();
    final text = '$_text';
    _text.clear();
    _saying.clear();
    add(TurnEnded(now(), status, text: text, error: error, limit: limit));
  }

  /// 正在想的那段想完了，记下来。
  void _closeThought() {
    final since = _thinkingSince;
    if (since == null) return;
    final at = now();
    final thought = ThoughtItem(text: '$_thought', started: since, elapsed: at.difference(since));
    _thinkingSince = null;
    _thought.clear();
    add(ThoughtRecorded(at, thought));
  }

  /// 这一轮说的话是调工具之前的开场白，收进过程。
  void _closeRound() {
    _closeThought();
    final note = '$_text'.trim();
    _text.clear();
    if (note.isNotEmpty) add(NoteRecorded(now(), note));
  }
}
