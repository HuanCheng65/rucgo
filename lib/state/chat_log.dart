/// 一段对话的事件日志：发生过的事按先后只追加（[ChatEvent]），界面上的各问、发给模型的
/// 历史、用户原话、核对记录、还没告诉模型的事都由它算出来（[ChatView]），不另存一份。
/// 当场问的与重开旧对话是同一条路：重开时把存着的记录换成事件，再照样算。
///
/// 正在输出的半句话不进日志（见 `chat_recorder.dart`）：断线重发时会作废，定下来才记。
///
/// 事件怎么写进文件见 `chat_log_writer.dart`，存着的怎么换回事件见 [eventsOf]。
library;

import '../agent/actions.dart';
import '../agent/agent_loop.dart' show AgentLimit;
import '../agent/chat.dart';
import '../agent/chat_cards.dart' show chatSnapshots;
import '../agent/children.dart';
import '../agent/citations.dart';
import '../agent/followups.dart';
import '../agent/intent_check.dart' show CheckRecord;
import '../agent/results.dart';
import '../agent/tasks/task.dart' show UserWords;
import '../agent/tasks/task_log.dart';
import '../agent/tool.dart' show ToolRun;
import '../agent/tools/format.dart' show hm, ymd;
import '../agent/views.dart';
import 'assistant_models.dart';

/// 对话里发生的一件事。
sealed class ChatEvent {
  const ChatEvent(this.at);

  final DateTime at;
}

/// 用户问了一句，新的一问开始。[asked] 不为空时，这句话是回答 Remi 的那个提问。
class QuestionSent extends ChatEvent {
  const QuestionSent(super.at, this.question, {this.asked});

  final String question;
  final String? asked;
}

/// 自动任务在后台醒了一次：没有用户的话，新的一问照样开始。
class WokenUp extends ChatEvent {
  const WokenUp(super.at);
}

/// 这一问写成的那条消息发给了模型。[answers] 不为空时它是那次 ask_user 的结果。
/// [reported] 是随它告诉模型的事有几件（见 [ModelNoteAdded]）。
class QuestionPosted extends ChatEvent {
  const QuestionPosted(super.at, this.message, {this.answers, this.reported = 0, this.before = const []});

  final ChatMessage message;

  /// 排在它前面、随它一起定下的几条（后台唤醒时，给上次没人回答的提问收尾）。
  final List<ChatMessage> before;
  final String? answers;
  final int reported;
}

/// 这一问正跑着时，主对话送来的一条被看到了：其中用户的原话从这时起算数。写给模型的那条随
/// [MessagesCommitted] 接进历史，这里不重复。
class MessageHeard extends ChatEvent {
  const MessageHeard(super.at, this.message);

  final MainMessage message;
}

/// 发给模型的几条消息定下来了，接在历史后面。
class MessagesCommitted extends ChatEvent {
  const MessagesCommitted(super.at, this.messages);

  final List<ChatMessage> messages;
}

/// 历史整个换成这几条（压缩）。用户原话、界面上的各问不受影响。
class HistoryReplaced extends ChatEvent {
  const HistoryReplaced(super.at, this.messages);

  final List<ChatMessage> messages;
}

/// 模型想完了一段。
class ThoughtRecorded extends ChatEvent {
  const ThoughtRecorded(super.at, this.thought);

  final ThoughtItem thought;
}

/// 模型调工具之前先说的那句话。
class NoteRecorded extends ChatEvent {
  const NoteRecorded(super.at, this.text);

  final String text;
}

class ToolCalled extends ChatEvent {
  const ToolCalled(super.at, this.call, this.topic, {required this.retryable});

  final ToolCall call;
  final StepTopic topic;
  final bool retryable;
}

class ToolReturned extends ChatEvent {
  const ToolReturned(super.at, this.callId, this.run, {this.turn});

  final String callId;
  final ToolRun run;

  /// 在第几问（[turnsView] 里的下标），重试时才给；为空是最后一问。编号由模型服务给，
  /// 有的服务每次请求都从头编，只凭编号认不准是哪一问的。
  final int? turn;
}

/// 用户在过程里重试一步；结果是接着的 [ToolReturned]。
class ToolRetried extends ChatEvent {
  const ToolRetried(super.at, this.callId, {required this.turn});

  final String callId;

  /// 同 [ToolReturned.turn]。
  final int turn;
}

/// Remi 停下来问用户。
class UserAsked extends ChatEvent {
  const UserAsked(super.at, this.ask);

  final AskView ask;
}

/// 这一问结束了。[text] 是最后一轮说的话，原样。
class TurnEnded extends ChatEvent {
  const TurnEnded(super.at, this.status, {this.text = '', this.error, this.limit});

  final ReplyStatus status;
  final String text;
  final Object? error;
  final AgentLimit? limit;
}

/// 用户在卡片上做成了一步。
class CardPressed extends ChatEvent {
  const CardPressed(super.at, this.action, this.acted);

  final CardAction action;
  final CardActed acted;
}

/// 卡片的内容变了（用户在写信页里改了草稿），没有办成什么：过程里不添一步。
class CardRevised extends ChatEvent {
  const CardRevised(super.at, this.action);

  final CardAction action;
}

/// 办成了一步，核对时要知道。
class IntentDone extends ChatEvent {
  const IntentDone(super.at, this.intent);

  final String intent;
}

/// 用户做过、模型还不知道的一件事，下一问时随消息告诉它。
class ModelNoteAdded extends ChatEvent {
  const ModelNoteAdded(super.at, this.note);

  final String note;
}

/// App 里别处放进来的一条，见 [PostedEntry]。界面上是 Remi 说的一段，下一问时告诉模型；不算
/// 用户的话，也不进核对记录。
class MessagePosted extends ChatEvent {
  const MessagePosted(
    super.at, {
    required this.source,
    required this.key,
    required this.text,
    this.children = const [],
    this.options = const [],
    this.received = '',
  });

  factory MessagePosted.of(PostedEntry e) => MessagePosted(
        e.at,
        source: e.source,
        key: e.key,
        text: e.text,
        children: e.children,
        options: e.options,
        received: e.received,
      );

  final String source;
  final String key;
  final String text;
  final List<ChildPart> children;
  final List<String> options;
  final String received;

  String get modelNote => [
        if (received.isNotEmpty) received,
        if (text.isEmpty)
          '${ymd(at)} ${hm(at)} 你看了上面的消息，没有告诉用户。'
        else ...[
          '${ymd(at)} ${hm(at)} 你在这段对话里主动发给用户一条（不是用户问的）：\n$text',
          if (options.isNotEmpty) '给出的选项：${options.join('、')}',
          for (final c in children)
            '说的是「${c.name}」（${c.address}）${switch (c.outcome) {
              ChildOutcome.done => '',
              ChildOutcome.update => '，还在办',
              ChildOutcome.asking => '，在等用户回答或确认',
              ChildOutcome.failed => '，没有办成',
            }}。',
        ],
      ].join('\n');
}

/// 发给模型的系统提示与工具定义定下来了。同一段对话里只在它们真的变了时才再记一次。
class PromptSet extends ChatEvent {
  const PromptSet(super.at, this.system, this.tools);

  final ChatMessage system;
  final List<ToolSpec> tools;
}

/// 插件记的一件自己的事（见 `AgentLog.record`）。
class PluginRecorded extends ChatEvent {
  const PluginRecorded(super.at, {required this.plugin, required this.kind, required this.data});

  final String plugin;
  final String kind;
  final Map<String, Object?> data;
}

/// 重开旧对话：以前答完的一问。
class TurnRestored extends ChatEvent {
  const TurnRestored(super.at, this.question, this.reply, {this.asked});

  final String question;
  final ReplyTurn reply;
  final String? asked;
}

/// 打开任务对话：任务卡、后台那几次、以前接着问的。核对记录与原话由任务自己的记录重建，
/// 不从这里算。
class TaskTurnsRestored extends ChatEvent {
  const TaskTurnsRestored(super.at, this.turns);

  final List<ChatTurn> turns;
}

/// 存着的对话记录换成事件。[replies] 是照记录还原好的各问（要取数、重建卡片，由打开的
/// 一方先做），与记录里的 [ChatTurnEntry] 一一对应。
///
/// 一问的记录在答完时才写，比那一问里办成的几步晚：那几步挪到那一问后面，与当场一致。
List<ChatEvent> eventsOf(List<TaskLogEntry> log, {required List<ReplyTurn> replies}) {
  final events = <ChatEvent>[];
  var turn = 0;
  for (final e in log) {
    switch (e) {
      case ChatTurnEntry(:final at, :final question, :final asked):
        events.add(TurnRestored(at, question, replies[turn++], asked: asked));
      case TaskMessagesEntry(:final at, :final messages):
        events.add(MessagesCommitted(at, messages));
      case TaskCompactedEntry(:final at, :final messages):
        events.add(HistoryReplaced(at, messages));
      case PluginEntry():
        events.addAll(pluginEvents([e]));
      case final PostedEntry posted:
        events.add(MessagePosted.of(posted));
      case TaskDoneEntry() || ChatCardsEntry() || ChatTitleEntry():
        break;
      case TaskRunEntry() || TaskAskEntry() || TaskCardEntry() || BuildRoundEntry():
        throw StateError('主对话的记录里不该有自动任务或制作页的条目');
    }
  }
  for (final e in log) {
    if (e is! TaskDoneEntry) continue;
    final next = events.indexWhere((t) => t is TurnRestored && !t.at.isBefore(e.at));
    events.insert(next < 0 ? events.length : next, IntentDone(e.at, e.intent));
  }
  return events;
}

/// 最后一件事的时刻。插件自己记的不算：对话没有往前走。
DateTime? lastMoved(List<ChatEvent> events) =>
    events.where((e) => e is! PluginRecorded && !(e is MessagePosted && e.text.isEmpty)).lastOrNull?.at;

/// 记录里插件记的那些事。
List<PluginRecorded> pluginEvents(List<TaskLogEntry> log) => [
      for (final e in log)
        if (e is PluginEntry) PluginRecorded(e.at, plugin: e.plugin, kind: e.event, data: e.data),
    ];

/// 从日志算出来的一份状态。[fold] 不改旧的，交回新的。
abstract interface class ChatView<S> {
  S get initial;
  S fold(S state, ChatEvent event);
}

/// 一段对话的日志。算过的视图跟着新事件往前走，不从头重算。
class ChatLog {
  final _events = <ChatEvent>[];
  final _states = <ChatView<Object?>, Object?>{};

  List<ChatEvent> get events => List.unmodifiable(_events);

  void add(ChatEvent event) {
    _events.add(event);
    for (final MapEntry(key: view, :value) in [..._states.entries]) {
      _states[view] = view.fold(value, event);
    }
  }

  S of<S>(ChatView<S> view) {
    if (!_states.containsKey(view)) _states[view] = _events.fold<S>(view.initial, view.fold);
    return _states[view] as S;
  }
}

/// 发给模型的历史，不含系统提示。
const historyView = _HistoryView();

class _HistoryView implements ChatView<List<ChatMessage>> {
  const _HistoryView();

  @override
  List<ChatMessage> get initial => const [];

  @override
  List<ChatMessage> fold(List<ChatMessage> state, ChatEvent event) => switch (event) {
        QuestionPosted(:final message, :final before) => [...state, ...before, message],
        MessagesCommitted(:final messages) => [...state, ...messages],
        HistoryReplaced(:final messages) => messages,
        _ => state,
      };
}

/// 现在用的系统提示与工具定义，还没问过为空。
const promptView = _PromptView();

class _PromptView implements ChatView<PromptSet?> {
  const _PromptView();

  @override
  PromptSet? get initial => null;

  @override
  PromptSet? fold(PromptSet? state, ChatEvent event) => event is PromptSet ? event : state;
}

/// 用户本人说过的话。
const wordsView = _WordsView();

class _WordsView implements ChatView<List<UserWords>> {
  const _WordsView();

  @override
  List<UserWords> get initial => const [];

  @override
  List<UserWords> fold(List<UserWords> state, ChatEvent event) => switch (event) {
        QuestionSent(:final at, :final question, :final asked) ||
        TurnRestored(:final at, :final question, :final asked) =>
          [...state, UserWords(text: question, at: at, question: asked)],
        MessageHeard(message: MainMessage(:final words?)) => [...state, words],
        _ => state,
      };
}

/// 还没告诉模型的事。
const pendingNotesView = _PendingNotesView();

class _PendingNotesView implements ChatView<List<String>> {
  const _PendingNotesView();

  @override
  List<String> get initial => const [];

  @override
  List<String> fold(List<String> state, ChatEvent event) => switch (event) {
        ModelNoteAdded(:final note) => [...state, note],
        MessagePosted(:final modelNote) => [...state, modelNote],
        // 重开时：在这一问之前放进来的，那时已经随它告诉模型了。
        TurnRestored(:final reply) when reply.status != ReplyStatus.failed => const [],
        QuestionPosted(:final reported) when reported > 0 => state.sublist(reported),
        _ => state,
      };
}

/// 核对记录：用户的原话与办成的几步，按先后。授权关建起来时算一次，之后跟着追加：用户
/// 的话由 [recordWords] 记，办成的一步授权关自己记（见 `AuthSession.executed`）。
///
/// 给了 [into] 就接在它后面。
CheckRecord checkRecordOf(ChatLog log, {CheckRecord? into}) {
  final record = into ?? CheckRecord();
  for (final e in log._events) {
    if (e case IntentDone(:final intent)) {
      record.done(intent);
    } else {
      recordWords(record, e);
    }
  }
  return record;
}

/// [event] 里有用户的话就记进核对记录。
void recordWords(CheckRecord record, ChatEvent event) {
  for (final w in wordsView.fold(const [], event)) {
    if (w.question case final asked?) {
      record.answered(question: asked, answer: w.text, at: w.at);
    } else {
      record.userSaid(w.text, at: w.at);
    }
  }
}

/// 界面上的各问。
const turnsView = _TurnsView();

class _TurnsView implements ChatView<List<ChatTurn>> {
  const _TurnsView();

  @override
  List<ChatTurn> get initial => const [];

  @override
  List<ChatTurn> fold(List<ChatTurn> state, ChatEvent event) {
    // 改最后一问。
    List<ChatTurn> last(ReplyTurn Function(ReplyTurn r) change) =>
        [...state.take(state.length - 1), change(state.last as ReplyTurn)];
    List<ChatTurn> trace(TraceItem item) => last((r) => r.copyWith(trace: [...r.trace, item]));
    // 同一问里编号重了的（有的服务每次请求都从头编），改最后一个。
    List<ChatTurn> step(int? turn, String id, StepView Function(StepView s) change) {
      final i = turn ?? state.length - 1;
      final reply = state[i] as ReplyTurn;
      final at = reply.trace.lastIndexWhere((t) => t is StepView && t.id == id);
      if (at < 0) throw StateError('没有编号为 $id 的步骤');
      return [...state]..[i] = reply.copyWith(trace: [...reply.trace]..[at] = change(reply.trace[at] as StepView));
    }

    switch (event) {
      case QuestionSent(:final at, :final question):
        return [...state, UserTurn(question), ReplyTurn(started: at)];
      case WokenUp(:final at):
        return [...state, ReplyTurn(started: at)];
      case QuestionPosted(:final answers?):
        // 问题在结果补上的同时算答了：在那之前出错（设置不全），问题还留着，下一句话还是
        // 回答它。
        return [
          for (final t in state)
            switch (t) {
              ReplyTurn(:final ask?) when ask.callId == answers => t.copyWith(ask: ask.done),
              _ => t,
            },
        ];
      case ThoughtRecorded(:final thought):
        return trace(thought);
      case NoteRecorded(:final text):
        return trace(NoteItem(text));
      case ToolCalled(:final call, :final topic, :final retryable):
        return trace(StepView(call: call, topic: topic, retryable: retryable));
      case ToolReturned(:final callId, :final run, :final turn):
        return step(turn, callId, (s) => s.finish(run));
      case ToolRetried(:final callId, :final turn):
        return step(turn, callId, (s) => s.retried);
      case UserAsked(:final ask):
        // 问题本身当作这一问的回答显示。
        return last((r) => r.copyWith(text: ask.question, ask: ask));
      case TurnEnded():
        return last((r) => _ended(r, event));
      case CardPressed(:final action, :final acted):
        final i = turnOfAction(state, action);
        // 后台那几条没有过程时间线，按下的事只告诉模型、记进核对记录。
        if (i < 0 || state[i] is! ReplyTurn) return state;
        final reply = state[i] as ReplyTurn;
        return [...state]..[i] = _recard(reply.copyWith(trace: [...reply.trace, ActionItem(acted.kind)]), action);
      case CardRevised(:final action):
        final i = turnOfAction(state, action);
        if (i < 0 || state[i] is! ReplyTurn) return state;
        return [...state]..[i] = _recard(state[i] as ReplyTurn, action);
      case TurnRestored(:final question, :final reply):
        return [...state, UserTurn(question), reply];
      case MessagePosted(:final at, :final source, :final text, :final children, :final options):
        if (text.isEmpty) return state;
        return [
          ...state,
          ReplyTurn(
            text: text,
            status: ReplyStatus.done,
            started: at,
            source: source,
            children: children,
            options: options,
          ),
        ];
      case TaskTurnsRestored(:final turns):
        return [...state, ...turns];
      case QuestionPosted() ||
            MessagesCommitted() ||
            HistoryReplaced() ||
            IntentDone() ||
            ModelNoteAdded() ||
            MessageHeard() ||
            PromptSet() ||
            PluginRecorded():
        return state;
    }
  }

  static ReplyTurn _ended(ReplyTurn r, TurnEnded e) {
    final elapsed = switch (r.started) {
      final from? => e.at.difference(from),
      null => null,
    };
    switch (e.status) {
      case ReplyStatus.running:
        throw StateError('结束的一问不会还在进行');
      case ReplyStatus.failed:
        return r.copyWith(text: r.ask?.question ?? e.text, status: e.status, error: e.error, elapsed: elapsed);
      case ReplyStatus.stopped:
        // 还没回来的那几步不会再有结果了，从过程里拿掉，只留做完的。
        return r.copyWith(
          text: r.ask?.question ?? e.text,
          trace: [
            for (final i in r.trace)
              if (i is! StepView || i.run != null) i,
          ],
          status: e.status,
          elapsed: elapsed,
        );
      case ReplyStatus.done:
        if (r.ask case final ask?) return r.copyWith(text: ask.question, status: e.status, elapsed: elapsed);
        final (text, trace) = _recoverAnswer(e.text, r.trace);
        final split = splitSuggestions(text);
        return r.copyWith(
          text: split.text,
          suggestions: split.suggestions,
          trace: trace,
          status: e.status,
          limit: e.limit,
          elapsed: elapsed,
        );
    }
  }

  /// 重开的一问：卡都是重建的，一张对一条快照；按下的那一张重记。
  static ReplyTurn _recard(ReplyTurn reply, CardAction action) {
    final restored = reply.restored;
    if (restored == null) return reply;
    return reply.withRestored([
      for (final (i, (card, _)) in reply.toolCards.indexed)
        if (actionsOf(card).any((a) => identical(a, action)))
          ...chatSnapshots([card], [_toolOf(restored[i])])
        else
          restored[i],
    ]);
  }

  /// 重建的卡原来是哪个工具放的：只有待确认卡要它（见 [chatSnapshots]），重建出来的
  /// 待确认卡已过期、按不了；申请表重开后还能交，记成交表的工具。
  static String _toolOf(CardSnapshot snapshot) => switch (snapshot.record) {
        ConfirmRecord(:final tool) => tool,
        ApplicationRecord() => 'hall_fill',
        MailRecord() => 'mail_draft',
        BookedRecord() || DoneRecord() => '',
      };

  /// 答完时认一认最后那段开场白是不是其实就是回答。
  ///
  /// 模型偶尔先把回答整个写完，再在同一轮里调一个工具（记一条记忆、放一个入口），
  /// 最后一轮就没什么可说的了。这时那段话在调工具时按开场白挪进了过程，回答反倒空着
  /// （2026-11-30 Echo 的截图：整段回答显示在思考下面）。所以：最后一轮什么都没写，
  /// 或者只写了一句短话、而那段开场白一看就是回答（带组件标签、来源标注，或者够长），
  /// 就把它挪回来当回答，短话接在后面。
  static (String, List<TraceItem>) _recoverAnswer(String text, List<TraceItem> trace) {
    final at = trace.lastIndexWhere((i) => i is NoteItem);
    if (at < 0) return (text, trace);
    final note = (trace[at] as NoteItem).text;
    final rest = text.trim();
    if (rest.isNotEmpty && !(rest.length < _shortTail && _answerLike(note))) return (text, trace);
    return (
      [note, if (rest.isNotEmpty) rest].join('\n\n'),
      [...trace]..removeAt(at),
    );
  }

  /// 答完时最后一轮这么短（字数）以内的，算「只写了一句短话」。
  static const _shortTail = 40;

  /// 开场白至少这么长（字数）就像是回答了：真开场白只有一句「我先查一下」。
  static const _answerLength = 160;

  static bool _answerLike(String note) =>
      note.length >= _answerLength ||
      citeMark.hasMatch(note) ||
      splitAnswer(note).any((s) => s is! TextSegment) ||
      note.contains('<suggestions>');
}

/// 正在输出、还没定下来的部分：这一轮说的话与正在想的那段。画的时候叠在最后一问上。
class ReplyDraft {
  const ReplyDraft({this.text = '', this.thought});

  final String text;

  /// 还没结束的那段思考。
  final ThoughtItem? thought;

  List<ChatTurn> over(List<ChatTurn> turns) {
    if (text.isEmpty && thought == null) return turns;
    final reply = turns.last as ReplyTurn;
    return [
      ...turns.take(turns.length - 1),
      reply.copyWith(text: text.isEmpty ? null : text, trace: [...reply.trace, ?thought]),
    ];
  }
}

/// 放着这个东西的卡片的那一问。同一个对象（一份申请）可能出现在几问的卡片里，取最后一次
/// 出现它的那一问；没有为 -1。
int turnOfAction(List<ChatTurn> turns, CardAction action) =>
    turns.lastIndexWhere((t) => cardsOf(t).any((c) => actionsOf(c).any((a) => identical(a, action))));

List<AssistantCard> cardsOf(ChatTurn turn) => switch (turn) {
      ReplyTurn(:final cards) => cards,
      TaskHeadTurn(:final card) => [card],
      TaskRunTurn(:final cards) => cards,
      UserTurn() => const <AssistantCard>[],
    };

/// 一张卡背后能按的东西，连同待确认的预约约成后换上的那几张卡里的。
Iterable<CardAction> actionsOf(AssistantCard card) sync* {
  final action = actionOf(card);
  if (action == null) return;
  yield action;
  if (action case ResultingAction(:final ToolOutput result)) {
    for (final inner in result.cards) {
      yield* actionsOf(inner);
    }
  }
}

/// 卡片背后能按的东西。逐类写全，不留缺省：新加一种卡要在这里接上，否则它的按键
/// 到不了模型、过程与核对记录。
CardAction? actionOf(AssistantCard card) => switch (card) {
      SpaceBookedCard(:final booking) => booking,
      CancelBookingCard(:final cancellation) => cancellation,
      HallFillCard(:final filling) => filling,
      RepairFillCard(:final filling) => filling,
      TaskCard(:final handle) => handle,
      PendingBookingCard(:final booking) => booking,
      PendingActionCard(:final action) => action,
      ActionResultCard(:final result) => result,
      DeclarationCard(:final declaration) => declaration,
      TaskConfirmCard(:final confirm) => confirm,
      MailDraftCard(:final draft) => draft,
      CoursesCard() || GradesCard() || BalanceCard() || LocationOffCard() || ChildCard() => null,
    };
