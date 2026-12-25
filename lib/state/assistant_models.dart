/// 助手对话界面状态模型：过程时间线项、对话轮次与会话状态。
library;

import '../agent/actions.dart' show CardActionKind;
import '../agent/agent_loop.dart' show AgentLimit;
import '../agent/attachments.dart';
import '../agent/chat.dart';
import '../agent/agents.dart';
import '../agent/quoted.dart';
import '../agent/results.dart';
import '../agent/speech.dart';
import '../agent/tasks/task.dart' show AgentTask;
import '../agent/tasks/task_log.dart';
import '../agent/tool.dart';
import '../agent/views.dart';

/// 一次回答的过程里的一条，按发生的先后排：思考、模型调工具前说的话、工具步骤。
sealed class TraceItem {
  const TraceItem();
}

/// 模型的一段思考（推理过程）。
class ThoughtItem extends TraceItem {
  const ThoughtItem({required this.text, required this.started, this.elapsed});

  final String text;
  final DateTime started;

  /// 想了多久。还在想时为空。
  final Duration? elapsed;

  bool get open => elapsed == null;

  Map<String, Object?> toJson() =>
      {'t': 'thought', 'text': text, 'started': started.toIso8601String(), 'elapsed': ?elapsed?.inMilliseconds};

  factory ThoughtItem.fromJson(Map<String, dynamic> j) => ThoughtItem(
        text: j['text'] as String,
        started: DateTime.parse(j['started'] as String),
        elapsed: switch (j['elapsed']) {
          final int ms => Duration(milliseconds: ms),
          _ => null,
        },
      );
}

/// 模型调工具之前先说的那句话（「我先查一下明天的课」）。它不是回答，收进过程里，
/// 在时间线上与思考分开画。
class NoteItem extends TraceItem {
  const NoteItem(this.text);

  final String text;

  Map<String, Object?> toJson() => {'t': 'note', 'text': text};

  factory NoteItem.fromJson(Map<String, dynamic> j) => NoteItem(j['text'] as String);
}

/// 一次工具调用在界面上的样子。
class StepView extends TraceItem {
  const StepView({
    required this.call,
    required this.topic,
    required this.retryable,
    this.run,
    this.retrying = false,
    this.writes = false,
  });

  final ToolCall call;
  final StepTopic topic;

  /// 没取到时能不能在界面上重试，见 [AgentTool.writes]。
  final bool retryable;

  /// 会改动学校系统或本机的数据，或叫别的 Agent 去办。
  final bool writes;

  /// 还在执行时为空。
  final ToolRun? run;

  /// 用户按了重试，正在重新取。
  final bool retrying;

  String get id => call.id;

  /// 学校系统那边没取到（整个调用出错，或者做成了但缺了几类）：过程行上算「没查
  /// 到」，结果里给重试。参数不对、这件事办不了这类是模型自己的事，它会改了再调，不
  /// 算没查到，也不给重试（重试只会把同样的参数再发一遍）。
  bool get failed => failures > 0;

  /// 没查到的有几项：整个调用出错算一项，缺了几类就算几项。
  int get failures => switch (run) {
        null => 0,
        ToolRun(:final output?) => output.missing.length,
        ToolRun(:final error) => error == null ? 0 : 1,
      };

  /// 对用户说的话（见 `speech.dart`），过程里不列。
  bool get speech => isSpeech(call.name);

  StepView finish(ToolRun run) => StepView(call: call, topic: topic, retryable: retryable, run: run, writes: writes);

  StepView get retried => StepView(call: call, topic: topic, retryable: retryable, run: run, retrying: true, writes: writes);
}

/// 用户在卡片上按下以后做成的一步（撤销预约、取消预约、提交申请），接在这一问的过程
/// 后面。
class ActionItem extends TraceItem {
  const ActionItem(this.kind);

  final CardActionKind kind;

  Map<String, Object?> toJson() => {'t': 'action', 'kind': kind.name};

  factory ActionItem.fromJson(Map<String, dynamic> j) => ActionItem(CardActionKind.values.byName(j['kind'] as String));
}

/// 模型问用户的一个问题与几个选项（`ask_user`）。
class AskView {
  const AskView({required this.callId, required this.question, required this.options, this.answered = false});

  final String callId;
  final String question;
  final List<String> options;

  /// 用户已经答了（点了选项或者自己写了一句）。
  final bool answered;

  AskView get done => AskView(callId: callId, question: question, options: options, answered: true);
}

sealed class ChatTurn {
  const ChatTurn();
}

class UserTurn extends ChatTurn {
  const UserTurn(this.text, {this.sent, this.quoted, this.edited = false});

  final String text;

  /// 随它发来的文件。
  final Sent? sent;

  /// 它回复的是哪一条。
  final QuotedMessage? quoted;

  /// 发出后改过，改之前办的留在下面。
  final bool edited;
}

enum ReplyStatus { running, done, stopped, failed }

class ReplyTurn extends ChatTurn {
  const ReplyTurn({
    this.text = '',
    this.trace = const [],
    this.status = ReplyStatus.running,
    this.error,
    this.suggestions = const [],
    this.ask,
    this.limit,
    this.started,
    this.elapsed,
    this.restored,
    this.groups,
    this.source,
    this.children = const [],
    this.options = const [],
    this.posted = const [],
    this.reactions = const {},
  });

  /// 不是在回答用户、由 App 里别处放进来的（`MessagePosted`）：谁放的。
  final String? source;

  /// 放进来的这一条说的是哪几件单独办的事：卡片跟着它显示。
  final List<ChildPart> children;

  /// 其中要用户回答的，给出的选项。
  final List<String> options;

  /// 放进来的分成几条说的，各是什么；[text] 是它们连起来的。
  final List<SaidMessage> posted;

  /// 用户给 [messages] 里第几条点了什么表情。
  final Map<int, String> reactions;

  /// 从对话记录重开的一问：卡片的快照，与 [toolCards] 一一对应（重建出来的卡一张对一条）。
  /// 按下一张卡时，别的卡照这里的重记。当场问的为空。
  final List<CardSnapshot>? restored;

  /// 同上，[restored] 当初按放出它们的卡怎么分组（[ChatTurnEntry.groups]），重记时照抄。
  final List<int>? groups;

  /// 回答的正文。流式显示时先放在这里；这一轮要是接着调了工具，这段话就挪进过程
  /// （[NoteItem]），这里清空：只有最后一轮（不再调工具的那一轮）的话才是回答。
  /// 例外见 [AssistantChat] 答完时的处理：模型先写完回答、再调了一个工具，最后一轮
  /// 又没写什么，那段话挪回来当回答。
  final String text;

  /// 过程，按发生的先后。
  final List<TraceItem> trace;
  final ReplyStatus status;

  /// [ReplyStatus.failed] 时的错误。
  final Object? error;

  /// 模型在回答末尾给的接着问建议，见 `followups.dart`。答完才有。
  final List<String> suggestions;

  /// 这一问停在一个问题上，等用户回答。
  final AskView? ask;

  /// 这一问碰到了防失控的兜底，回答是凭已经查到的内容整理的（见 [AgentLoop]）。
  final AgentLimit? limit;

  /// 用户发问的时刻。
  final DateTime? started;

  /// 从发问到这一问结束（答完、停下或出错）用了多久。进行中为空。
  final Duration? elapsed;

  /// 对用户说的几条，按先后。用工具发的各是一条；直接写成回答的是一条，接在最后。
  List<SaidMessage> get messages => [
        ...said,
        if (posted.isEmpty && text.trim().isNotEmpty) SaidMessage(text, open: status == ReplyStatus.running),
      ];

  /// [messages] 里除去直接写成回答的。
  List<SaidMessage> get said => posted.isNotEmpty
      ? posted
      : [
          for (final s in trace.whereType<StepView>())
            if (s.call.name == tellUserName && (s.run == null || s.run!.output != null))
              ?SaidMessage.read(s.call.arguments, open: s.run == null),
        ];

  /// 对用户说的全部，连成一份。
  String get answer => said.isEmpty ? text : joinSaid(messages);

  /// Remi 给用户那句话加的表情。
  String? get reaction => switch (trace.lastWhere(
        (i) => i is StepView && i.call.name == reactName && i.run?.output != null,
        orElse: () => const NoteItem(''),
      )) {
        StepView(:final call) => readReaction(call.arguments),
        _ => null,
      };

  /// 用户给第 [index] 条点了 [emoji]，为空是取消。
  ReplyTurn reacted(int index, String? emoji) => copyWith(
        reactions: {
          for (final MapEntry(:key, :value) in reactions.entries)
            if (key != index) key: value,
          index: ?emoji,
        },
      );

  /// 过程里要列出来的。
  List<TraceItem> get process => [for (final i in trace) if (!(i is StepView && i.speech)) i];

  List<StepView> get steps => [for (final i in trace) if (i is StepView && !i.speech) i];

  /// 这一问里各段思考加起来的时长，只算想完了的。
  Duration get thoughtTime =>
      trace.whereType<ThoughtItem>().fold(Duration.zero, (sum, t) => sum + (t.elapsed ?? Duration.zero));

  bool get hasThoughts => trace.any((i) => i is ThoughtItem);

  /// 正在想的那一段：过程的最后一条是还没结束的思考。
  ThoughtItem? get thinkingNow => switch (trace.lastOrNull) {
        final ThoughtItem t when t.open => t,
        _ => null,
      };

  /// 本次回答的结果卡，按各步完成的先后。同一份申请、同一封邮件这一问里改了几次，只留最后
  /// 一张：前面那几张已经过时，留着只会多出「已在下方更新」的空行。
  List<AssistantCard> get cards => [for (final (card, _) in toolCards) card];

  /// 同上，连同放出每张卡的工具名（记进对话记录要用，见 [AssistantCard.snapshot]）。
  List<(AssistantCard, String)> get toolCards {
    final all = [
      for (final s in steps)
        if (s.run?.output case final ToolOutput output)
          for (final card in output.cards) (card, s.call.name),
    ];
    return [
      for (final (i, (card, tool)) in all.indexed)
        if (card case ActionCard(reissued: true, :final action)
            when all.skip(i + 1).any((later) => switch (later.$1) {
                  ActionCard(action: final next) => identical(next, action),
                  _ => false,
                })) ...[] else
          (card, tool),
    ];
  }

  /// 本次回答里给了编号的数据，后来的覆盖先前的（同一编号再查一次是新的那份），见
  /// [mergeItems]。
  Map<String, ViewItem> get items => [
        for (final s in steps)
          if (s.run?.output case final ToolOutput output) output.items,
      ].fold(const {}, mergeItems);

  ReplyTurn copyWith({
    String? text,
    List<TraceItem>? trace,
    ReplyStatus? status,
    Object? error,
    List<String>? suggestions,
    AskView? ask,
    AgentLimit? limit,
    Duration? elapsed,
    Map<int, String>? reactions,
  }) =>
      ReplyTurn(
        text: text ?? this.text,
        trace: trace ?? this.trace,
        status: status ?? this.status,
        error: error ?? this.error,
        suggestions: suggestions ?? this.suggestions,
        ask: ask ?? this.ask,
        limit: limit ?? this.limit,
        started: started,
        elapsed: elapsed ?? this.elapsed,
        restored: restored,
        groups: groups,
        source: source,
        children: children,
        options: options,
        posted: posted,
        reactions: reactions ?? this.reactions,
      );

  ReplyTurn withRestored(List<CardSnapshot> snapshots) => ReplyTurn(
        text: text,
        trace: trace,
        status: status,
        error: error,
        suggestions: suggestions,
        ask: ask,
        limit: limit,
        started: started,
        elapsed: elapsed,
        restored: snapshots,
        groups: groups,
        source: source,
        children: children,
        options: options,
        posted: posted,
        reactions: reactions,
      );
}

class ChatState {
  const ChatState({this.turns = const [], this.history = const []});

  final List<ChatTurn> turns;

  /// 发给模型的历史，不含系统提示（每问一次按当时重写）。
  final List<ChatMessage> history;

  bool get busy => switch (turns.lastOrNull) {
        ReplyTurn(status: ReplyStatus.running) => true,
        _ => false,
      };
}


/// 任务对话开头的那张任务卡。
class TaskHeadTurn extends ChatTurn {
  const TaskHeadTurn(this.card);

  final TaskCard card;
}

/// 后台唤醒的一次：时刻与「自动任务」、过程行、一段话、几张卡。
class TaskRunTurn extends ChatTurn {
  const TaskRunTurn(this.task, this.entry, this.cards);

  final AgentTask task;

  final TaskRunEntry entry;
  final List<AssistantCard> cards;
}

