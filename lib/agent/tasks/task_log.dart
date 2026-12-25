/// 一段任务对话的记录，也是主对话的对话记录（见 `chat_store.dart`）：给模型的消息（每次后台唤醒与用户接着问的，原样存下）、界面上的
/// 几条（后台那一次说了什么、放了哪些卡、用户问了什么），以及卡片后来的结局。只追加。
///
/// 给模型的消息原样存、原样接着发：后台每次唤醒只在末尾追加，系统提示、工具与之前的
/// 消息一字不变，前缀缓存才命中。
///
/// 卡片背后的对象（能撤销的预约、待确认的那一步）带着闭包，存不下来；这里存的是重建
/// 它们要的数据（见 [TaskCardRecord]），打开任务对话时再造。
library;

import 'package:flutter/foundation.dart';

import '../attachments.dart';
import '../chat.dart';
import '../agents.dart';
import '../mail_draft.dart';
import '../quoted.dart';
import '../speech.dart' show SaidMessage;
import '../tools/format.dart';
import '../tools/todo.dart' show WorkStep;
import '../views.dart' show ViewItem;
import 'task_result.dart' show spokenPath;
import 'task.dart' show UserWords;

/// 记录的格式版本。改成 agentic 以前的记录不读（那些任务已失效，不打开记录）。
const taskLogFormat = 2;

/// 记录里的一条。
sealed class TaskLogEntry {
  const TaskLogEntry(this.at);

  final DateTime at;

  Map<String, Object?> body();

  Map<String, Object?> toJson() => {'v': taskLogFormat, 'at': at.toIso8601String(), ...body()};

  factory TaskLogEntry.fromJson(Map<String, dynamic> json) {
    if (json['v'] != taskLogFormat) throw FormatException('任务记录的格式不是第 $taskLogFormat 版：${json['kind']}');
    final at = DateTime.parse(json['at'] as String);
    List<ChatMessage> messages() => [for (final m in json['messages'] as List) ChatMessage.fromJson(m as Map<String, dynamic>)];
    return switch (json['kind']) {
      'messages' => TaskMessagesEntry(at, messages()),
      'compacted' => TaskCompactedEntry(at, messages()),
      'run' => TaskRunEntry(
          at,
          run: json['run'] as int,
          headline: json['headline'] as String,
          steps: [
            for (final s in json['steps'] as List)
              (text: (s as Map)['text'] as String, denied: s['denied'] as String?),
          ],
          text: json['text'] as String,
          cards: [for (final c in json['cards'] as List) TaskCardRecord.fromJson(c as Map<String, dynamic>)],
          ok: json['ok'] as bool? ?? true,
          said: switch (json['said']) {
            final Map<String, dynamic> said => UserWords.fromJson(said),
            _ => null,
          },
          heard: [for (final w in json['heard'] as List? ?? const []) UserWords.fromJson(w as Map<String, dynamic>)],
          options: (json['options'] as List? ?? const []).cast<String>(),
          answer: json['answer'] as String? ?? '',
          work: [
            for (final w in json['work'] as List? ?? const [])
              (step: WorkStep((w as Map)['text'] as String, w['status'] as String), steps: w['steps'] as int),
          ],
          calls: json['calls'] as int? ?? 0,
          took: switch (json['took']) {
            final int seconds => Duration(seconds: seconds),
            _ => null,
          },
          sources: _sources(json['sources']),
          files: (json['files'] as List? ?? const []).cast<String>(),
          given: (json['given'] as List? ?? const []).cast<String>(),
          error: json['error'] as String?,
          end: switch (json['end']) {
            final String name => TaskRunEnd.values.byName(name),
            _ => TaskRunEnd.done,
          },
          late: json['late'] as int?,
        ),
      'ask' => TaskAskEntry(at, question: json['question'] as String, answer: json['answer'] as String, files: _files(json['files'])),
      'card' => TaskCardEntry(
          at,
          of: DateTime.parse(json['of'] as String),
          index: json['index'] as int,
          outcome: CardOutcome.values.byName(json['outcome'] as String),
        ),
      'done' => TaskDoneEntry(at, json['intent'] as String),
      'result' => TaskResultEntry(
          at,
          path: json['path'] as String? ?? spokenPath,
          text: json['text'] as String,
          sources: _sources(json['sources']),
        ),
      'result_undone' => TaskResultUndoneEntry(at),
      'reviewed' => TaskReviewedEntry(at),
      'turn' => ChatTurnEntry(
          at,
          question: json['question'] as String,
          asked: json['asked'] as String?,
          files: _files(json['files']),
          quoted: QuotedMessage.fromJson(json['quoted']),
          answer: json['answer'] as String,
          headline: json['headline'] as String?,
          steps: (json['steps'] as List).cast<String>(),
          cards: [for (final c in json['cards'] as List) cardSnapshotFromJson(c as Map<String, dynamic>)],
          status: ChatTurnStatus.values.byName(json['status'] as String),
          ask: switch (json['ask']) {
            final Map<String, dynamic> a => (question: a['question'] as String, options: (a['options'] as List).cast<String>()),
            _ => null,
          },
          groups: (json['groups'] as List?)?.cast<int>(),
          reply: json['reply'] as Map<String, dynamic>?,
          edits: json['edits'] as bool? ?? false,
        ),
      'cards' => ChatCardsEntry(
          at,
          of: DateTime.parse(json['of'] as String),
          cards: [for (final c in json['cards'] as List) cardSnapshotFromJson(c as Map<String, dynamic>)],
          groups: (json['groups'] as List?)?.cast<int>(),
          acted: (json['acted'] as List?)?.cast<String>(),
        ),
      'title' => ChatTitleEntry(at, json['title'] as String),
      'opened' => ChatOpenedEntry(at, json['by'] as String),
      'posted' => PostedEntry(
          at,
          source: json['source'] as String,
          key: json['key'] as String,
          text: json['text'] as String,
          children: [for (final c in json['children'] as List? ?? const []) ChildPart.fromJson(c as Map<String, dynamic>)],
          options: (json['options'] as List? ?? const []).cast<String>(),
          received: json['received'] as String? ?? '',
          messages: [for (final m in json['messages'] as List? ?? const []) SaidMessage.fromJson(m as Map<String, dynamic>)],
        ),
      'reacted' => ReactedEntry(
          at,
          of: DateTime.parse(json['of'] as String),
          index: json['index'] as int,
          about: json['about'] as String,
          emoji: json['emoji'] as String?,
          source: json['source'] as String?,
        ),
      'rewound' => ChatRewoundEntry(at),
      'plugin' => PluginEntry(
          at,
          plugin: json['plugin'] as String,
          event: json['event'] as String,
          data: json['data'] as Map<String, dynamic>,
        ),
      'build' => BuildRoundEntry(
          at,
          items: (json['items'] as List).cast<Map<String, dynamic>>(),
          todos: (json['todos'] as List? ?? const []).cast<Map<String, dynamic>>(),
          ask: json['ask'] as Map<String, dynamic>?,
        ),
      final other => throw FormatException('不认识的任务记录：$other'),
    };
  }
}

/// 发给模型的几条消息，接在之前的后面：后台唤醒的一轮（`<task_run>`、Remi 的回复、工具
/// 调用与结果），或用户在任务对话里接着问的一轮。每一轮定下来就记一条。
@immutable
class TaskMessagesEntry extends TaskLogEntry {
  const TaskMessagesEntry(super.at, this.messages);

  final List<ChatMessage> messages;

  @override
  Map<String, Object?> body() => {
        'kind': 'messages',
        'messages': [for (final m in messages) m.toJson(withReasoning: true)],
      };
}

/// 对话太长压缩过：之前的消息全部换成这几条。
@immutable
class TaskCompactedEntry extends TaskLogEntry {
  const TaskCompactedEntry(super.at, this.messages);

  final List<ChatMessage> messages;

  @override
  Map<String, Object?> body() => {
        'kind': 'compacted',
        'messages': [for (final m in messages) m.toJson(withReasoning: true)],
      };
}

/// 后台办成的一步，办完立刻记下：进程在这一轮当中没了，下一次唤醒时核对记录里仍有
/// 它（【已办理】），不会再办一次。
@immutable
class TaskDoneEntry extends TaskLogEntry {
  const TaskDoneEntry(super.at, this.intent);

  final String intent;

  @override
  Map<String, Object?> body() => {'kind': 'done', 'intent': intent};
}

/// 一份结果改过以后的全文，记在改它的那一次 [TaskRunEntry] 前面。每改一次记一条，以前的都留着，撤销时退回上一条（见 `task_result.dart`）。
@immutable
class TaskResultEntry extends TaskLogEntry {
  const TaskResultEntry(super.at, {required this.path, required this.text, this.sources = const {}});

  /// 工作区里的完整路径，认得出是哪一份。
  final String path;

  /// Markdown，来源标注还在；标注到的来源在 [sources]。
  final String text;
  final Map<String, ViewItem> sources;

  @override
  Map<String, Object?> body() => {
        'kind': 'result',
        'path': path,
        'text': text,
        if (sources.isNotEmpty) 'sources': _sourcesJson(sources),
      };
}

/// 用户撤销了结果的最后一次修改。
@immutable
class TaskResultUndoneEntry extends TaskLogEntry {
  const TaskResultUndoneEntry(super.at);

  @override
  Map<String, Object?> body() => {'kind': 'result_undone'};
}

/// 用户看过、满意了，按下「完成」。以后又办过的不算。
@immutable
class TaskReviewedEntry extends TaskLogEntry {
  const TaskReviewedEntry(super.at);

  @override
  Map<String, Object?> body() => {'kind': 'reviewed'};
}

/// 后台那一次怎么结束的：办完了、停下来等用户、用户叫停、没有办成。
enum TaskRunEnd { done, asking, stopped, failed }

/// 清单上的一项，与归在它下面的有几行。
typedef WorkRecord = ({WorkStep step, int steps});

/// 后台唤醒的一次在界面上的样子：过程行的标题与几步、写给用户的一段话、几张卡。
/// 什么都没说、也没有卡的一次不记。
@immutable
class TaskRunEntry extends TaskLogEntry {
  const TaskRunEntry(
    super.at, {
    required this.run,
    required this.headline,
    required this.steps,
    required this.text,
    this.cards = const [],
    this.ok = true,
    this.said,
    this.heard = const [],
    this.options = const [],
    this.answer = '',
    this.work = const [],
    this.calls = 0,
    this.took,
    this.sources = const {},
    this.files = const [],
    this.given = const [],
    this.end = TaskRunEnd.done,
    this.late,
    this.error,
  });

  /// 第几次唤醒。
  final int run;

  /// 过程行的标题（「已办理」「待你确认」「已查看」）。
  final String headline;

  /// 过程行展开后的几步；[denied] 不为空的那步以警示色写没通过核对的原因。
  final List<({String text, String? denied})> steps;

  /// 列了清单的：清单停在什么样，[steps] 依次有几行归在每一项下面。没列的为空。
  final List<WorkRecord> work;

  /// 写给用户的话，也是通知的正文。
  final String text;

  final List<TaskCardRecord> cards;

  /// 这一次办成了、或没出问题；要用户处理的（待确认、连续失败）为假。
  final bool ok;

  /// 这一次是用户在主对话里说了一句才办的：那句原话。到点自己醒的为空。
  final UserWords? said;

  /// 办的途中用户又说的几句，见 `RunningTask`。
  final List<UserWords> heard;

  /// 停在提问上时的选项。
  final List<String> options;

  /// 同 [text]，来源标注还在；没有标注的为空串。以前的记录里是另写的完整结果。
  final String answer;

  /// 一共做了几步（[steps] 里同类的并成了一行），用了多久。以前的记录没有，步数为 0。
  final int calls;
  final Duration? took;

  /// [answer] 标注到的来源，按编号。
  final Map<String, ViewItem> sources;

  /// 随 [text] 交给用户的文件，工作区里的路径。
  final List<String> files;

  /// 这一次收到的文件，工作区里的路径。
  final List<String> given;

  final TaskRunEnd end;

  /// 要准时的任务晚了多久才开始，按分钟；准时的、不要求准时的为空。
  final int? late;

  /// 没有办成时错误的原文，只在「复制错误信息」时给出；[text] 里写的是给用户看的原因。
  final String? error;

  @override
  Map<String, Object?> body() => {
        'kind': 'run',
        'run': run,
        'headline': headline,
        'steps': [for (final s in steps) {'text': s.text, 'denied': ?s.denied}],
        'text': text,
        'cards': [for (final c in cards) c.toJson()],
        if (!ok) 'ok': false,
        'said': ?said?.toJson(),
        if (heard.isNotEmpty) 'heard': [for (final w in heard) w.toJson()],
        if (options.isNotEmpty) 'options': options,
        if (answer.isNotEmpty) 'answer': answer,
        if (work.isNotEmpty)
          'work': [for (final w in work) {'text': w.step.text, 'status': w.step.status, 'steps': w.steps}],
        if (calls > 0) 'calls': calls,
        'took': ?took?.inSeconds,
        if (sources.isNotEmpty) 'sources': _sourcesJson(sources),
        if (files.isNotEmpty) 'files': files,
        if (given.isNotEmpty) 'given': given,
        if (end != TaskRunEnd.done) 'end': end.name,
        'late': ?late,
        'error': ?error,
      };
}

/// 用户在任务对话里接着问的一问一答，界面重建用（给模型的在 [TaskMessagesEntry] 里）。
@immutable
class TaskAskEntry extends TaskLogEntry {
  const TaskAskEntry(super.at, {required this.question, required this.answer, this.files = const []});

  final String question;

  /// 随这一问发来的文件。
  final List<SentFile> files;
  final String answer;

  @override
  Map<String, Object?> body() => {
        'kind': 'ask',
        'question': question,
        if (files.isNotEmpty) 'files': [for (final f in files) f.toJson()],
        'answer': answer,
      };
}

/// 卡片后来怎样了：撤销了、按了办理、按了暂不。重建卡片时照这个设好状态，不然重开
/// 任务对话，撤销过的又显示成能撤销、处理过的又显示成待确认。
enum CardOutcome { undone, done, declined }

/// 一张卡的结局。[of] 是那张卡所在的那一次（[TaskRunEntry.at]），[index] 是第几张。
@immutable
class TaskCardEntry extends TaskLogEntry {
  const TaskCardEntry(super.at, {required this.of, required this.index, required this.outcome});

  final DateTime of;
  final int index;
  final CardOutcome outcome;

  @override
  Map<String, Object?> body() => {'kind': 'card', 'of': of.toIso8601String(), 'index': index, 'outcome': outcome.name};
}

/// 主对话的一问（只在对话记录里）：用户的原话、Remi 的回答、过程行、几张卡。[at] 是
/// 发问的时刻。重开旧对话时照它画出来；核对记录也用它的原话重建。
@immutable
class ChatTurnEntry extends TaskLogEntry {
  const ChatTurnEntry(
    super.at, {
    required this.question,
    required this.answer,
    required this.steps,
    required this.cards,
    required this.status,
    this.asked,
    this.files = const [],
    this.quoted,
    this.headline,
    this.ask,
    this.groups,
    this.reply,
    this.edits = false,
  });

  /// 用户的原话。只发了文件时是空串。
  final String question;

  /// 随这一问发来的文件，放在这段对话的 /files 下。
  final List<SentFile> files;

  /// 用户回复的是哪一条。
  final QuotedMessage? quoted;

  /// 用户把上一句改成了这一句，之前办的都留着。
  final bool edits;

  /// 这句话回答的是 Remi 的哪个提问（ask_user）；新起的一问为空。
  final String? asked;

  /// 回答正文，去掉了来源标注。
  final String answer;

  /// 过程行的标题与展开后的几步，按当时的界面写好的文字。没调工具的为空。
  final String? headline;
  final List<String> steps;

  /// 这一问放出的卡（只供看的不记），见 [AssistantCard.snapshot]。
  final List<CardSnapshot> cards;

  final ChatTurnStatus status;

  /// 这一问停在 Remi 的提问上：问题与选项。重开后还能接着答。
  final ({String question, List<String> options})? ask;

  /// 同一问，卡换成 [cards]。
  ChatTurnEntry withCards(List<CardSnapshot> cards) => ChatTurnEntry(
        at,
        question: question,
        answer: answer,
        steps: steps,
        cards: cards,
        status: status,
        asked: asked,
        files: files,
        quoted: quoted,
        headline: headline,
        ask: ask,
        groups: groups,
        reply: reply,
        edits: edits,
      );

  /// [cards] 按放出它们的卡分组，每组几张（只供看的卡为 0）。与 [reply] 一起写；
  /// 以前的记录没有。
  final List<int>? groups;

  /// 这一问当时在界面上的完整样子（过程、思考、回答原文、组件引用的数据），重开时照
  /// 它原样画，见 `state/reply_archive.dart`。以前的记录没有，只能按上面几项简画。
  final Map<String, dynamic>? reply;

  @override
  Map<String, Object?> body() => {
        'kind': 'turn',
        'question': question,
        'asked': ?asked,
        if (files.isNotEmpty) 'files': [for (final f in files) f.toJson()],
        'quoted': ?quoted?.toJson(),
        'answer': answer,
        'headline': ?headline,
        'steps': steps,
        'cards': [for (final c in cards) cardSnapshotToJson(c)],
        'status': status.name,
        if (ask case (:final question, :final options)) 'ask': {'question': question, 'options': options},
        'groups': ?groups,
        'reply': ?reply,
        if (edits) 'edits': true,
      };
}

enum ChatTurnStatus { done, stopped, failed }

/// 主对话里某一问的卡后来变了（撤销了、交上了、暂不办理）：那一问的卡换成这几张。
/// [of] 是那一问的 [ChatTurnEntry.at]。
@immutable
class ChatCardsEntry extends TaskLogEntry {
  const ChatCardsEntry(super.at, {required this.of, required this.cards, this.groups, this.acted});

  final DateTime of;
  final List<CardSnapshot> cards;

  /// 同 [ChatTurnEntry.groups]。
  final List<int>? groups;

  /// 那一问过程后面接着的、用户在卡片上做成的几步（`CardActionKind` 的名字），全部。
  final List<String>? acted;

  @override
  Map<String, Object?> body() => {
        'kind': 'cards',
        'of': of.toIso8601String(),
        'cards': [for (final c in cards) cardSnapshotToJson(c)],
        'groups': ?groups,
        'acted': ?acted,
      };
}

/// 用户给这段对话改的名字。
@immutable
class ChatTitleEntry extends TaskLogEntry {
  const ChatTitleEntry(super.at, this.title);

  final String title;

  @override
  Map<String, Object?> body() => {'kind': 'title', 'title': title};
}

/// 这段对话由哪个插件开的，另起时记一次。App 自己开的不记。
@immutable
class ChatOpenedEntry extends TaskLogEntry {
  const ChatOpenedEntry(super.at, this.by);

  final String by;

  @override
  Map<String, Object?> body() => {'kind': 'opened', 'by': by};
}

/// 插件记的一件自己的事：哪个插件、什么事、内容，原样存。三种对话的记录里都可能有。
@immutable
class PluginEntry extends TaskLogEntry {
  const PluginEntry(super.at, {required this.plugin, required this.event, required this.data});

  final String plugin;
  final String event;
  final Map<String, Object?> data;

  @override
  Map<String, Object?> body() => {'kind': 'plugin', 'plugin': plugin, 'event': event, 'data': data};
}

/// 不是在回答用户、由 App 里别处放进来的一条（自动任务的结果、简报）。[source] 是谁放的，
/// [key] 是它自己的编号：同一处的同一条只放一次。不算用户说的话。
@immutable
class PostedEntry extends TaskLogEntry {
  const PostedEntry(
    super.at, {
    required this.source,
    required this.key,
    required this.text,
    this.children = const [],
    this.options = const [],
    this.received = '',
    this.messages = const [],
  });

  final String source;
  final String key;

  /// 空的是没有告诉用户：界面上不显示，只让模型记得 [received]。
  final String text;

  /// 说的是哪几件单独办的事，见 [ChildPart]；[text] 为空的是看过、还没有告诉用户的几件。
  final List<ChildPart> children;

  /// 其中要用户回答的，给出的选项。
  final List<String> options;

  /// Remi 收到什么消息才说了这一条，写给模型看的。
  final String received;

  /// 分成几条说的，各是什么；[text] 是它们连起来的。
  final List<SaidMessage> messages;

  @override
  Map<String, Object?> body() => {
        'kind': 'posted',
        'source': source,
        'key': key,
        'text': text,
        if (children.isNotEmpty) 'children': [for (final c in children) c.toJson()],
        if (options.isNotEmpty) 'options': options,
        if (received.isNotEmpty) 'received': received,
        if (messages.isNotEmpty) 'messages': [for (final m in messages) m.toJson()],
      };
}

/// 用户给 Remi 的一条消息点了表情；[emoji] 为空是取消。同一条后来的算数。
@immutable
class ReactedEntry extends TaskLogEntry {
  const ReactedEntry(super.at, {required this.of, required this.index, required this.about, this.emoji, this.source});

  /// 那一问的 [ChatTurnEntry.at] 或 [PostedEntry.at]，与其中的第几条。
  final DateTime of;
  final int index;

  /// 那一条的开头。
  final String about;
  final String? emoji;

  /// 那一条是谁主动发的（[PostedEntry.source]），回答里的为空。
  final String? source;

  @override
  Map<String, Object?> body() =>
      {'kind': 'reacted', 'of': of.toIso8601String(), 'index': index, 'about': about, 'emoji': ?emoji, 'source': ?source};
}

/// 用户改了最后那一句重新问：前面最后一问作废。接着是一条 [TaskCompactedEntry]，写着那一问之前的历史。
@immutable
class ChatRewoundEntry extends TaskLogEntry {
  const ChatRewoundEntry(super.at);

  @override
  Map<String, Object?> body() => {'kind': 'rewound'};
}

/// 去掉作废的几问：读对话记录都先过这一道，别处不用再管。
List<TaskLogEntry> withoutRewound(List<TaskLogEntry> log) {
  if (!log.any((e) => e is ChatRewoundEntry)) return log;
  final out = <TaskLogEntry>[];
  for (final e in log) {
    if (e is! ChatRewoundEntry) {
      out.add(e);
      continue;
    }
    final last = out.lastIndexWhere((e) => e is ChatTurnEntry);
    if (last < 0) continue;
    final at = out.removeAt(last).at;
    out.removeWhere((e) => e is ChatCardsEntry && e.of == at || e is ReactedEntry && e.of == at);
  }
  return out;
}

/// 主对话里一张卡此刻的样子：重建要的数据与结局（没有结局的待确认卡重开时已过期）。
typedef CardSnapshot = ({TaskCardRecord record, CardOutcome? outcome});

Map<String, Object?> cardSnapshotToJson(CardSnapshot c) => {...c.record.toJson(), 'outcome': ?c.outcome?.name};

CardSnapshot cardSnapshotFromJson(Map<String, dynamic> json) => (
      record: TaskCardRecord.fromJson(json),
      outcome: switch (json['outcome']) {
        final String name => CardOutcome.values.byName(name),
        _ => null,
      },
    );

/// 重建卡片要的数据。
sealed class TaskCardRecord {
  const TaskCardRecord();

  Map<String, Object?> toJson();

  factory TaskCardRecord.fromJson(Map<String, dynamic> json) => switch (json['kind']) {
        'booked' => BookedRecord(
            place: json['place'] as String,
            date: DateTime.parse(json['date'] as String),
            from: Duration(minutes: json['from'] as int),
            to: Duration(minutes: json['to'] as int),
            people: json['people'] as int?,
            reservationId: json['reservation'] as String?,
          ),
        'confirm' => ConfirmRecord(
            tool: json['tool'] as String,
            intent: json['intent'] as String,
            title: json['title'] as String,
            lines: (json['lines'] as List).cast<String>(),
          ),
        'application' => ApplicationRecord(
            matterId: json['matter_id'] as int,
            matter: json['matter'] as String,
            appointmentId: json['appointment'] as int?,
            form: Map<String, Object?>.from(json['form'] as Map),
          ),
        'done' => DoneRecord(
            title: json['title'] as String,
            lines: (json['lines'] as List).cast<String>(),
            action: json['action'] as String,
          ),
        'mail' => MailRecord(MailDraftData.fromJson(json['draft'] as Map<String, dynamic>)),
        final other => throw FormatException('不认识的任务卡片：$other'),
      };
}

/// 后台约下的一段：卡上给「撤销」。撤销时按 [reservationId] 现取预约记录认出那一条。
@immutable
class BookedRecord extends TaskCardRecord {
  const BookedRecord({
    required this.place,
    required this.date,
    required this.from,
    required this.to,
    this.people,
    this.reservationId,
  });

  final String place;
  final DateTime date;
  final Duration from;
  final Duration to;
  final int? people;

  /// 约成后认出的那条预约；认不出（成长空间的一单）为空，那时不给撤销。
  final String? reservationId;

  @override
  Map<String, Object?> toJson() => {
        'kind': 'booked',
        'place': place,
        'date': date.toIso8601String(),
        'from': from.inMinutes,
        'to': to.inMinutes,
        'people': ?people,
        'reservation': ?reservationId,
      };
}

/// 后台没办成、要用户按的一步（核对没通过、每次确认档、撤不回而原话没明确授权的）。
/// 按「办理」等于用户在任务对话里说「办理：<这一步>」，Remi 重查后照办；重查出的这一步
/// 与 [intent] 一字不差时由代码直接放行，不一样就再出一张卡并说明哪里变了。
@immutable
class ConfirmRecord extends TaskCardRecord {
  const ConfirmRecord({required this.tool, required this.intent, required this.title, required this.lines});

  /// 这一步的工具名与写给核对模型的那句（[WriteStep.intent]）。
  final String tool;
  final String intent;
  final String title;
  final List<String> lines;

  @override
  Map<String, Object?> toJson() => {'kind': 'confirm', 'tool': tool, 'intent': intent, 'title': title, 'lines': lines};
}

/// 申请表要用户看过、补好再交的：打开任务对话时带着预约号（成长空间占下的那一单）
/// 重新打开那张表，填上后台填过的内容，放成申请卡。
@immutable
class ApplicationRecord extends TaskCardRecord {
  const ApplicationRecord({required this.matterId, required this.matter, required this.form, this.appointmentId});

  final int matterId;
  final String matter;

  /// 成长空间占下的那一单（`appointment_id`）：申请表凭它带出约下的时段。别的事项为空。
  final int? appointmentId;

  /// 后台填过的各栏：栏目名 → 值；重复表是各行「列名 → 值」的数组。
  final Map<String, Object?> form;

  @override
  Map<String, Object?> toJson() => {
        'kind': 'application',
        'matter_id': matterId,
        'matter': matter,
        'appointment': ?appointmentId,
        'form': form,
      };
}

/// 主对话里起草的一封邮件：重开后接着改、接着发。自动任务里没有。
@immutable
class MailRecord extends TaskCardRecord {
  const MailRecord(this.draft);

  final MailDraftData draft;

  @override
  Map<String, Object?> toJson() => {'kind': 'mail', 'draft': draft.toJson()};
}

/// 后台办成的别的事（报名、提交）：只显示结果。
@immutable
class DoneRecord extends TaskCardRecord {
  const DoneRecord({required this.title, required this.lines, required this.action});

  final String title;
  final List<String> lines;

  /// 办的是哪一类（[ActionKind] 的名字）。
  final String action;

  @override
  Map<String, Object?> toJson() => {'kind': 'done', 'title': title, 'lines': lines, 'action': action};
}

/// 制作页的一轮（只在建应用的对话记录里，见 `AppProject.chat`）：这一轮界面上添的几项、
/// 做完时的步骤清单、停在模型的提问上时的问题。项的写法由制作页定（见 `build_job.dart`），
/// 这里原样存。给模型的消息照样记在 [TaskMessagesEntry]、[TaskCompactedEntry] 里。
@immutable
class BuildRoundEntry extends TaskLogEntry {
  const BuildRoundEntry(super.at, {required this.items, this.todos = const [], this.ask});

  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> todos;

  /// 停在模型的提问上：问题、选项、那次调用的编号。
  final Map<String, dynamic>? ask;

  @override
  Map<String, Object?> body() => {'kind': 'build', 'items': items, 'todos': todos, 'ask': ?ask};
}

/// 发给模型的历史：各轮的消息按先后接起来，压缩过的从压缩那里算起。
List<ChatMessage> taskHistory(List<TaskLogEntry> log) {
  var history = <ChatMessage>[];
  for (final e in log) {
    switch (e) {
      case TaskMessagesEntry(:final messages):
        history.addAll(messages);
      case TaskCompactedEntry(:final messages):
        history = [...messages];
      case TaskResultEntry() || TaskResultUndoneEntry() || TaskReviewedEntry() || TaskRunEntry() || TaskAskEntry() || TaskCardEntry() || TaskDoneEntry() || ChatTurnEntry() || ChatCardsEntry() ||
            ChatTitleEntry() || ChatOpenedEntry() || BuildRoundEntry() || PluginEntry() || PostedEntry() || ReactedEntry() || ChatRewoundEntry():
        break;
    }
  }
  return history;
}

/// 对话里还没说过的、用户在页面上的操作：最后一批消息之后，用户在任务对话的卡片上撤销了的、暂不
/// 办理的、交上的，各一句。下次唤醒（或打开任务对话后的第一问）随消息告诉 Remi，免得它
/// 重约刚撤销的那一段。按「办理」的不在这里：那一下就是一句发给 Remi 的话。
List<String> unreportedCardNotes(List<TaskLogEntry> log) {
  final runs = {for (final e in log) if (e is TaskRunEntry) e.at: e.cards};
  final notes = <String>[];
  for (final e in log) {
    switch (e) {
      case TaskMessagesEntry() || TaskCompactedEntry():
        notes.clear();
      case TaskCardEntry(:final of, :final index, :final outcome):
        final record = runs[of]?[index] ?? (throw StateError('卡片记录指向不存在的一张：$of 第 $index 张'));
        if (_cardNote(record, outcome) case final String note) notes.add(note);
      case TaskResultUndoneEntry():
        notes.add('用户撤销了上一次修改，文件已恢复成修改前的内容');
      case TaskResultEntry() || TaskReviewedEntry() || TaskRunEntry() || TaskAskEntry() || TaskDoneEntry() || PluginEntry():
        break;
      case ChatTurnEntry() || ChatCardsEntry() || ChatTitleEntry() || ChatOpenedEntry() || BuildRoundEntry() || PostedEntry() ||
            ReactedEntry() || ChatRewoundEntry():
        throw StateError('任务记录里不该有主对话或制作页的条目');
    }
  }
  return notes;
}

String? _cardNote(TaskCardRecord record, CardOutcome outcome) => switch ((record, outcome)) {
      (BookedRecord(:final place, :final date, :final from, :final to), CardOutcome.undone) =>
        '用户撤销了约下的 $place ${ymd(date)}（${weekdayName(date)}）${clockOf(from)}-${clockOf(to)}',
      (ConfirmRecord(:final intent), CardOutcome.declined) => '用户对这一步选了暂不办理：$intent',
      (ApplicationRecord(:final matter), CardOutcome.done) => '用户在卡片上交上了申请表「$matter」',
      _ => null,
    };

Map<String, ViewItem> _sources(Object? json) => {
      for (final MapEntry(:key, :value) in (json as Map<String, dynamic>? ?? const {}).entries)
        key: ?ViewItem.fromJson(value as Map<String, dynamic>, image: (_) => null),
    };

Map<String, Object?> _sourcesJson(Map<String, ViewItem> sources) =>
    {for (final MapEntry(:key, :value) in sources.entries) key: ?value.toJson()};

List<SentFile> _files(Object? json) => [
      for (final f in json as List? ?? const []) SentFile.fromJson(f as Map<String, dynamic>),
    ];
