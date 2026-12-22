/// 主对话里一问在界面上的样子怎么记进对话记录（[archiveReply]），重开时怎么照原样还原
/// （[restoreReply]）。
///
/// 记的是界面画这一问要的全部东西：过程（思考、调工具前说的话、每一步查了什么、查到
/// 几条、缺了哪类、被拦下的原因、卡片上做成的几步）、回答原文（组件标签与来源角标都
/// 在）、组件按编号引用的数据、只供看的结果卡。还原出来的是一个普通的 [ReplyTurn]，
/// 与当时用的是同一套画法。
///
/// 能按的卡不在这里记：它们照旧按 `chat_cards.dart` 记成快照、重建（约下的还能撤销，
/// 没按的已过期），这里只记「这里放的是第几张卡」，还原时换上重建出来的那几张。
///
/// 回答里放过的图（[FigureItem]）字节较大，另存成对话附带的文件，记录里只写文件名。
///
/// 各类数据自己的写法在各自的类上（[ViewItem.toJson]、[StepTopic.toJson]、
/// [DisplayCard.toJson]、[AppLink.toJson] 以及它们用到的通知、事项、路线、天气），这里
/// 只负责拼起来，并处理卡片的引用与出错的那句话。
///
/// 以前的记录（没有这份存档）由 [legacyReply] 换成同样的 [ReplyTurn]：只有文字、过程
/// 行上的几句话和卡片，画法仍是同一套。
library;

import 'dart:typed_data';

import '../agent/actions.dart';
import '../agent/agent_loop.dart' show AgentLimit;
import '../agent/authorization.dart' show AuthNote, AuthNoteKind;
import '../agent/chat.dart' show ToolCall;
import '../agent/results.dart';
import '../agent/tasks/task_log.dart' show ChatTurnEntry, ChatTurnStatus;
import '../agent/tool.dart' show ToolRun;
import '../agent/views.dart';
import '../l10n/l10n.dart';
import '../ui/assistant/assistant_labels.dart' show chatFailure, stepFailure;
import 'assistant.dart';

/// 记录的格式版本。读到别的版本不认，按以前的记录处理（[legacyReply]）。
const replyArchiveFormat = 1;

/// 还原出来的出错：当时界面上写的那句话。过程行与回答末尾的出错说明照它写。
class ArchivedFailure implements Exception {
  const ArchivedFailure(this.text);

  final String text;

  @override
  String toString() => text;
}

/// 能按的数据背后是哪个东西，与 [AssistantCard] 的对上（同一个对象）。
Object? _itemKey(ViewItem item) => switch (item) {
      BookedItem(:final booking) => booking,
      FillingItem(:final card) => card.filling,
      CancelItem(:final card) => card.cancellation,
      PendingBookingItem(:final card) => card.booking,
      PendingActionItem(:final card) => card.action,
      RepairFillItem(:final card) => card.filling,
      TaskItem(:final card) => card.handle,
      ActionResultItem(:final card) => card.result,
      ConfirmItem(:final card) => card.confirm,
      DeclarationItem(:final card) => card.declaration,
      MailDraftItem(:final card) => card.draft,
      _ => null,
    };

Object? _cardKey(AssistantCard card) => switch (card) {
      SpaceBookedCard(:final booking) => booking,
      HallFillCard(:final filling) => filling,
      CancelBookingCard(:final cancellation) => cancellation,
      PendingBookingCard(:final booking) => booking,
      PendingActionCard(:final action) => action,
      RepairFillCard(:final filling) => filling,
      TaskCard(:final handle) => handle,
      ActionResultCard(:final result) => result,
      TaskConfirmCard(:final confirm) => confirm,
      DeclarationCard(:final declaration) => declaration,
      MailDraftCard(:final draft) => draft,
      CoursesCard() || GradesCard() || BalanceCard() || LocationOffCard() || AppBuildCard() => null,
    };

/// 把一问记下。[cards] 是这一问的 [ReplyTurn.toolCards] 里的卡，按快照分组记在别处，
/// 这里按下标引用。[putImage] 收下要另存的图（文件名、字节）。
Map<String, Object?> archiveReply(
  ReplyTurn reply, {
  required L10n l10n,
  required List<AssistantCard> cards,
  required void Function(String name, Uint8List bytes) putImage,
}) {
  int? cardIndex(Object? key) {
    if (key == null) return null;
    final i = cards.lastIndexWhere((c) => identical(_cardKey(c), key));
    return i < 0 ? null : i;
  }

  Map<String, Object?>? item(ViewItem item) {
    if (item.acts || item is DeclarationItem) {
      final i = cardIndex(_itemKey(item));
      return i == null ? null : {'type': 'card', 'card': i};
    }
    if (item case final FigureItem figure) putImage(figure.file, figure.bytes);
    return item.toJson();
  }

  Map<String, Object?>? card(AssistantCard card) {
    if (card case final DisplayCard display) return display.toJson();
    final i = cardIndex(_cardKey(card));
    // 同一份申请填了几次，只留最后一张（见 [ReplyTurn.toolCards]）：前面那几张不记。
    if (i == null || !identical(cards[i], card)) return null;
    return {'card': i};
  }

  Map<String, Object?> step(StepView s) {
    final run = s.run;
    final output = run?.output;
    return {
      't': 'step',
      'call': {'id': s.call.id, 'name': s.call.name, 'arguments': s.call.arguments},
      'topic': s.topic.toJson(),
      if (run != null)
        'run': {
          'failure': ?run.failure,
          if (run.error != null && output == null) 'error': stepFailure(l10n, s),
          if (run.auth case final AuthNote note) 'auth': {'kind': note.kind.name, 'detail': ?note.detail},
          if (run.halt) 'halt': true,
          if (output != null)
            'output': {
              if (output.data case {'id': final String id}) 'id': id,
              if (output.counts.isNotEmpty) 'counts': {for (final MapEntry(:key, :value) in output.counts.entries) key.name: value},
              if (output.missing.isNotEmpty) 'missing': [for (final k in output.missing) k.name],
              'location': ?output.location?.name,
              if (output.items.isNotEmpty)
                'items': {
                  for (final MapEntry(:key, :value) in output.items.entries)
                    key: ?item(value),
                },
              if (output.cards.isNotEmpty) 'cards': [for (final c in output.cards) ?card(c)],
            },
        },
    };
  }

  return {
    'v': replyArchiveFormat,
    'text': reply.text,
    'status': reply.status.name,
    if (reply.error case final Object error) 'error': chatFailure(l10n, error),
    if (reply.suggestions.isNotEmpty) 'suggestions': reply.suggestions,
    'limit': ?reply.limit?.name,
    'started': ?reply.started?.toIso8601String(),
    'elapsed': ?reply.elapsed?.inMilliseconds,
    'trace': [
      for (final i in reply.trace)
        switch (i) {
          final ThoughtItem t => t.toJson(),
          final NoteItem n => n.toJson(),
          final ActionItem a => a.toJson(),
          final StepView s => step(s),
        },
    ],
  };
}

/// 记录里另存的图的文件名，重开前先把它们读出来。
Set<String> archivedImages(Map<String, dynamic> reply) {
  final out = <String>{};
  void walk(Object? v) {
    if (v is Map) {
      if (v['type'] == 'figure' && v['file'] is String) out.add(v['file'] as String);
      v.values.forEach(walk);
    } else if (v is List) {
      v.forEach(walk);
    }
  }

  walk(reply);
  return out;
}

/// 照记录还原一问。[cards] 是按快照重建出来的卡，按 [ChatTurnEntry.groups] 分好组，
/// 下标与记录里引用的对得上。[acted] 不为空时换掉过程后面那几步（后来又按过卡片）。
/// [images] 是读出来的图。认不出的格式为空，由调用方退回简画。
ReplyTurn? restoreReply(
  Map<String, dynamic> json, {
  required List<List<AssistantCard>> cards,
  required Map<String, Uint8List> images,
  List<String>? acted,
}) {
  if (json['v'] != replyArchiveFormat) return null;

  ViewItem? wrap(AssistantCard card) => switch (card) {
        final ActionResultCard c => ActionResultItem(c),
        final HallFillCard c => FillingItem(c),
        final TaskConfirmCard c => ConfirmItem(c),
        final MailDraftCard c => MailDraftItem(c),
        _ => null,
      };

  Map<String, ViewItem> items(Map<String, dynamic> json) {
    final out = <String, ViewItem>{};
    for (final MapEntry(:key, :value) in json.entries) {
      final v = value as Map<String, dynamic>;
      if (v['type'] == 'card') {
        final group = cards.elementAtOrNull(v['card'] as int) ?? const [];
        // 一张待确认卡按下以后换上了几张（约下的预约、要接着填的申请）：第一张占它的
        // 编号，其余的另起编号，由排版接在回答最后。
        for (final (i, card) in group.indexed) {
          if (wrap(card) case final ViewItem item) out[i == 0 ? key : '$key~$i'] = item;
        }
      } else if (ViewItem.fromJson(v, image: (file) => images[file]) case final ViewItem item) {
        out[key] = item;
      }
    }
    return out;
  }

  StepView step(Map<String, dynamic> json) {
    final call = json['call'] as Map<String, dynamic>;
    final run = json['run'] as Map<String, dynamic>?;
    final output = run?['output'] as Map<String, dynamic>?;
    return StepView(
      call: ToolCall(id: call['id'] as String, name: call['name'] as String, arguments: call['arguments'] as String),
      topic: StepTopic.fromJson(json['topic'] as Map<String, dynamic>),
      // 重开以后不再重试：那一次的参数、编号都已失效，要查就重新问。
      retryable: false,
      run: run == null
          ? null
          : ToolRun(
              content: '',
              failure: run['failure'] as String?,
              error: switch (run['error']) {
                final String text => ArchivedFailure(text),
                _ => null,
              },
              auth: switch (run['auth']) {
                final Map<String, dynamic> a =>
                  AuthNote(AuthNoteKind.values.byName(a['kind'] as String), detail: a['detail'] as String?),
                _ => null,
              },
              halt: run['halt'] as bool? ?? false,
              output: output == null
                  ? null
                  : ToolOutput(
                      data: switch (output['id']) {
                        final String id => {'id': id},
                        _ => null,
                      },
                      counts: {
                        for (final MapEntry(:key, :value) in (output['counts'] as Map<String, dynamic>? ?? const {}).entries)
                          DataKind.values.byName(key): value as int,
                      },
                      missing: {for (final k in output['missing'] as List? ?? const []) DataKind.values.byName(k as String)},
                      location: switch (output['location']) {
                        final String name => LocationUse.values.byName(name),
                        _ => null,
                      },
                      items: items(output['items'] as Map<String, dynamic>? ?? const {}),
                      cards: [
                        for (final c in output['cards'] as List? ?? const [])
                          if ((c as Map<String, dynamic>)['card'] case final int i)
                            ...cards.elementAtOrNull(i) ?? const <AssistantCard>[]
                          else
                            ?DisplayCard.fromJson(c),
                      ],
                    ),
            ),
    );
  }

  final trace = <TraceItem>[
    for (final i in json['trace'] as List)
      if (switch ((i as Map<String, dynamic>)['t']) {
        'thought' => ThoughtItem.fromJson(i),
        'note' => NoteItem.fromJson(i),
        'action' when acted == null => ActionItem.fromJson(i),
        'step' => step(i),
        _ => null,
      }
          case final TraceItem item)
        item,
    for (final kind in acted ?? const <String>[]) ActionItem(CardActionKind.values.byName(kind)),
  ];
  final status = ReplyStatus.values.byName(json['status'] as String);
  return ReplyTurn(
    text: json['text'] as String,
    trace: trace,
    status: status == ReplyStatus.running ? ReplyStatus.stopped : status,
    error: switch (json['error']) {
      final String text => ArchivedFailure(text),
      _ => null,
    },
    suggestions: (json['suggestions'] as List?)?.cast<String>() ?? const [],
    limit: switch (json['limit']) {
      final String name => AgentLimit.values.byName(name),
      _ => null,
    },
    started: switch (json['started']) {
      final String at => DateTime.parse(at),
      _ => null,
    },
    elapsed: _duration(json['elapsed']),
  );
}

Duration? _duration(Object? ms) => ms is int ? Duration(milliseconds: ms) : null;

/// 以前的对话记录里的一问（没有 [ChatTurnEntry.reply]）换成 [ReplyTurn]：回答只有文字，
/// 过程是记下的那几句话（每句一步，[ArchivedTopic]），卡片挂在最后一步上。没有过程也
/// 没有卡的，只有文字。
ReplyTurn legacyReply(ChatTurnEntry e, List<AssistantCard> cards, {required String failed, List<String>? acted}) {
  final lines = [...e.steps];
  if (lines.isEmpty && cards.isNotEmpty) lines.add(e.headline ?? '');
  final trace = <TraceItem>[
    for (final (i, line) in lines.indexed)
      StepView(
        call: ToolCall(id: 'past_$i', name: '', arguments: '{}'),
        topic: ArchivedTopic(line.isEmpty ? null : line),
        retryable: false,
        run: ToolRun(content: '', output: ToolOutput(data: null, cards: i == lines.length - 1 ? cards : const [])),
      ),
    for (final kind in acted ?? const <String>[]) ActionItem(CardActionKind.values.byName(kind)),
  ];
  return ReplyTurn(
    text: e.answer,
    trace: trace,
    status: switch (e.status) {
      ChatTurnStatus.done => ReplyStatus.done,
      ChatTurnStatus.stopped => ReplyStatus.stopped,
      ChatTurnStatus.failed => ReplyStatus.failed,
    },
    error: e.status == ChatTurnStatus.failed ? ArchivedFailure(failed) : null,
    started: e.at,
  );
}
