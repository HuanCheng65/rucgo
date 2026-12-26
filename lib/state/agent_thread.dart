/// 一段对话：发生过的事、它的内核、一问怎么跑。主对话、任务对话、后台的自动任务、做应用、到点单独问的
/// 一次都是它，差别只在各自备好的系统提示、工具、授权与这一问的消息，以及事件怎么画、存在哪。
library;

import 'dart:async';

import '../agent/agent_loop.dart';
import '../agent/agent_run.dart';
import '../agent/agent_session.dart';
import '../agent/authorization.dart' show AuthSession;
import '../agent/chat.dart';
import '../agent/agents.dart' show AgentMessage;
import '../agent/llm_client.dart' show ChatModel;
import '../agent/tool.dart' show ImageSupport, ToolHost;
import '../plugins/kernel.dart';
import 'agent_log.dart';
import 'assistant_models.dart';
import 'chat_log.dart';
import 'chat_recorder.dart';

class AgentThread {
  AgentThread({required this.now, this._onAdded});

  final DateTime Function() now;

  /// 日志里添了一件事（已经在里面了）：写进文件、重画界面由调用方管。
  final void Function(ChatEvent event)? _onAdded;

  late final _recorder = ChatRecorder(now: now, onAdded: _added);
  final _session = AgentSession();

  /// 与授权有关的事实。定下以后，用户说的话跟着记进它的核对记录；以前说过的由建它的一方带上
  /// （见 [checkRecordOf]）。
  AuthSession? auth;

  AgentConversation? _conversation;
  Kernel? _app;

  /// 发生过的事。界面、发给模型的历史、用户原话都由它算。
  ChatLog get log => _recorder.log;

  /// 发给模型的历史，不含系统提示。
  List<ChatMessage> get history => log.of(historyView);

  /// 界面上的各问，连同正在输出的那半句。
  List<ChatTurn> get turns => _recorder.turns;

  /// 停在一个还没答的提问上时，那次 [askName] 调用的编号。
  String? pendingAsk(String askName) => AgentSession.pendingAsk(history, askName);

  /// 这段对话的内核，还没 [open] 过为空。
  Kernel? get kernel => _conversation?.kernel;

  void add(ChatEvent event) => _recorder.add(event);

  /// 从存着的记录里换来的：已经在文件里，不再写一遍。
  void restore(Iterable<ChatEvent> events) => events.forEach(log.add);

  void _added(ChatEvent event) {
    if (auth case final auth?) recordWords(auth.record, event);
    _onAdded?.call(event);
    if (_conversation case final open?) unawaited(open.kernel.emit(agentLogAdded, event));
  }

  /// 在 [app] 上开它的内核，开着的接着用。[app] 换了才重开。[plugins] 是这一段另外要装的。
  Kernel open(Kernel app, String profile, {List<Plugin> Function()? plugins, int? maxRounds}) {
    if (_conversation case final open? when identical(_app, app)) return open.kernel;
    close();
    _app = app;
    final conversation = _conversation = AgentConversation.open(
      app,
      profile,
      maxRounds: maxRounds,
      extra: [
        ConversationLogPlugin(AgentLog(log: () => log, add: add, now: now)),
        ...?plugins?.call(),
      ],
    );
    return conversation.kernel;
  }

  /// 跑一问，历史的最后一条是这一问刚加上的。事件原样交出去，调用方看过以后用 [apply] 记下。各项
  /// 见 [AgentSession.run]。[incoming] 取走途中送到的消息：其中用户的原话当场算数。
  Stream<AgentEvent> run({
    required ChatModel model,
    required ChatMessage system,
    required ToolHost tools,
    required Future<void> cancelled,
    bool newQuestion = true,
    Future<int> Function()? window,
    int? restAt,
    bool withReasoning = true,
    ImageSupport? images,
    List<AgentMessage> Function()? incoming,
  }) {
    _recorder.prompt(system, tools.specs);
    return _session.run(
      conversation: _conversation ?? (throw StateError('这段对话还没有打开')),
      model: model,
      system: system,
      tools: tools,
      history: history,
      cancelled: cancelled,
      newQuestion: newQuestion,
      window: window,
      restAt: restAt,
      withReasoning: withReasoning,
      images: images,
      incoming: incoming == null
          ? null
          : () => [
              for (final message in incoming())
                () {
                  add(MessageHeard(now(), message));
                  return message.block();
                }(),
            ],
    );
  }

  /// 循环走了一步，记下来。
  void apply(AgentEvent event, {bool Function(ToolCall call) retryable = _never}) =>
      _recorder.apply(event, retryable: retryable);

  static bool _never(ToolCall call) => false;

  /// 这一问没有跑完就结束了（出错、换了对话）。
  void end(ReplyStatus status, {Object? error}) => _recorder.end(status, error: error);

  void close() {
    _conversation?.close();
    _conversation = null;
  }
}
