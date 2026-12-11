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
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../agent/actions.dart';
import '../agent/agent_loop.dart' show AgentLimit;
import '../agent/authorization.dart' show AuthNote, AuthNoteKind;
import '../agent/campus/session.dart';
import '../agent/chat.dart' show ToolCall;
import '../agent/places/amap_route.dart';
import '../agent/places/campus_places.dart' show LngLat;
import '../agent/results.dart';
import '../agent/tool.dart' show ToolRun;
import '../agent/views.dart';
import '../l10n/l10n.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/notice.dart';
import '../systems/reserve/reserve.dart' show ReserveApproval;
import '../systems/visitor/visitor.dart' show VisitorStatus;
import '../ui/assistant/assistant_labels.dart' show chatFailure, stepFailure;
import 'assistant.dart';

/// 记录的格式版本。读到别的版本不认，退回简画。
const replyArchiveFormat = 1;

/// 还原出来的出错：当时界面上写的那句话。过程行与回答末尾的出错说明照它写。
class ArchivedFailure implements Exception {
  const ArchivedFailure(this.text);

  final String text;

  @override
  String toString() => text;
}

/// 只供看的结果卡：照内容记下，还原时原样画。别的卡能按，按快照重建。
bool _displayOnly(AssistantCard card) =>
    card is CoursesCard || card is GradesCard || card is BalanceCard || card is LocationOffCard;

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
      CoursesCard() || GradesCard() || BalanceCard() || LocationOffCard() => null,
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
    return _encodeItem(item, putImage);
  }

  Map<String, Object?>? card(AssistantCard card) {
    if (_displayOnly(card)) return _encodeCard(card);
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
      'topic': _encodeTopic(s.topic),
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
          ThoughtItem(:final text, :final started, :final elapsed) => {
              't': 'thought',
              'text': text,
              'started': started.toIso8601String(),
              'elapsed': ?elapsed?.inMilliseconds,
            },
          NoteItem(:final text) => {'t': 'note', 'text': text},
          ActionItem(:final kind) => {'t': 'action', 'kind': kind.name},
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
      } else if (_decodeItem(v, images) case final ViewItem item) {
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
      topic: _decodeTopic(json['topic'] as Map<String, dynamic>),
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
                            ?_decodeCard(c),
                      ],
                    ),
            ),
    );
  }

  final trace = <TraceItem>[
    for (final i in json['trace'] as List)
      if (switch ((i as Map<String, dynamic>)['t']) {
        'thought' => ThoughtItem(
            text: i['text'] as String,
            started: DateTime.parse(i['started'] as String),
            elapsed: _duration(i['elapsed']),
          ),
        'note' => NoteItem(i['text'] as String),
        'action' when acted == null => ActionItem(CardActionKind.values.byName(i['kind'] as String)),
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

String? _date(DateTime? d) => d?.toIso8601String();

DateTime? _parseDate(Object? v) => v is String ? DateTime.parse(v) : null;

DateTime _at(Object? v) => DateTime.parse(v as String);

Uri? _uri(Object? v) => v is String ? Uri.parse(v) : null;

// ---------------------------------------------------------------------------
// 一步查了什么
// ---------------------------------------------------------------------------

Map<String, Object?> _encodeTopic(StepTopic t) => switch (t) {
      DayTopic(:final from, :final to) => {'k': 'day', 'from': _date(from), 'to': _date(to)},
      ExamsTopic(:final from, :final to) => {'k': 'exams', 'from': ?_date(from), 'to': ?_date(to)},
      GradesTopic() => {'k': 'grades'},
      CampusSearchTopic(:final query, :final site) => {'k': 'campusSearch', 'query': ?query, 'site': ?site},
      CampusReadTopic(:final title) => {'k': 'campusRead', 'title': ?title},
      CampusImageTopic(:final title) => {'k': 'campusImage', 'title': ?title},
      CardTopic(:final month) => {'k': 'card', 'month': ?_date(month)},
      CreditProgressTopic() => {'k': 'credit'},
      CourseSearchTopic(:final query) => {'k': 'courseSearch', 'query': ?query},
      FinanceTopic() => {'k': 'finance'},
      CrowdTopic() => {'k': 'crowd'},
      ExternalTopic(:final service, :final tool) => {'k': 'external', 'service': service, 'tool': tool},
      PlaceSearchTopic(:final query) => {'k': 'place', 'query': ?query},
      RouteTopic(:final to, :final mode) => {'k': 'route', 'to': ?to, 'mode': mode.name},
      WeatherTopic(:final where) => {'k': 'weather', 'where': ?where},
      SpacesTopic(:final date) => {'k': 'spaces', 'date': ?_date(date)},
      ClassroomsTopic(:final date) => {'k': 'classrooms', 'date': ?_date(date)},
      HallSearchTopic(:final query) => {'k': 'hallSearch', 'query': query},
      HallStatusTopic() => {'k': 'hallStatus'},
      SpaceBookTopic(:final place) => {'k': 'spaceBook', 'place': ?place},
      BookingCancelTopic(:final listing) => {'k': 'bookingCancel', 'listing': listing},
      HallFillTopic(:final matter) => {'k': 'hallFill', 'matter': ?matter},
      HallSubmitTopic(:final matter) => {'k': 'hallSubmit', 'matter': ?matter},
      MemorySaveTopic(:final text) => {'k': 'memorySave', 'text': ?text},
      MemorySearchTopic(:final query) => {'k': 'memorySearch', 'query': ?query},
      MemoryDeleteTopic() => {'k': 'memoryDelete'},
      ConversationSearchTopic(:final query) => {'k': 'conversationSearch', 'query': ?query},
      AskTopic() => {'k': 'ask'},
      ActivitySearchTopic(:final scope, :final query) => {'k': 'activitySearch', 'scope': scope, 'query': ?query},
      ActivityJoinTopic(:final name) => {'k': 'activityJoin', 'name': ?name},
      VisitorBookTopic(:final listing) => {'k': 'visitorBook', 'listing': listing},
      CardLossTopic(:final unloss) => {'k': 'cardLoss', 'unloss': unloss},
      EvaluationFillTopic(:final listing) => {'k': 'evaluationFill', 'listing': listing},
      EvaluationSubmitTopic() => {'k': 'evaluationSubmit'},
      TaskCreateTopic(:final name) => {'k': 'taskCreate', 'name': ?name},
      TaskNoteTopic() => {'k': 'taskNote'},
      TaskDoneTopic() => {'k': 'taskDone'},
      TaskCancelTopic(:final listing) => {'k': 'taskCancel', 'listing': listing},
      UnknownTopic() => {'k': 'unknown'},
    };

StepTopic _decodeTopic(Map<String, dynamic> j) {
  String? s(String key) => j[key] as String?;
  bool b(String key) => j[key] as bool? ?? false;
  return switch (j['k']) {
    'day' => DayTopic(_at(j['from']), _at(j['to'])),
    'exams' => ExamsTopic(_parseDate(j['from']), _parseDate(j['to'])),
    'grades' => const GradesTopic(),
    'campusSearch' => CampusSearchTopic(s('query'), site: s('site')),
    'campusRead' => CampusReadTopic(s('title')),
    'campusImage' => CampusImageTopic(s('title')),
    'card' => CardTopic(month: _parseDate(j['month'])),
    'credit' => const CreditProgressTopic(),
    'courseSearch' => CourseSearchTopic(s('query')),
    'finance' => const FinanceTopic(),
    'crowd' => const CrowdTopic(),
    'external' => ExternalTopic(s('service')!, s('tool')!),
    'place' => PlaceSearchTopic(s('query')),
    'route' => RouteTopic(s('to'), TravelMode.values.byName(s('mode')!)),
    'weather' => WeatherTopic(s('where')),
    'spaces' => SpacesTopic(_parseDate(j['date'])),
    'classrooms' => ClassroomsTopic(_parseDate(j['date'])),
    'hallSearch' => HallSearchTopic(s('query')!),
    'hallStatus' => const HallStatusTopic(),
    'spaceBook' => SpaceBookTopic(s('place')),
    'bookingCancel' => BookingCancelTopic(listing: b('listing')),
    'hallFill' => HallFillTopic(s('matter')),
    'hallSubmit' => HallSubmitTopic(s('matter')),
    'memorySave' => MemorySaveTopic(s('text')),
    'memorySearch' => MemorySearchTopic(s('query')),
    'memoryDelete' => const MemoryDeleteTopic(),
    'conversationSearch' => ConversationSearchTopic(s('query')),
    'ask' => const AskTopic(),
    'activitySearch' => ActivitySearchTopic(scope: s('scope')!, query: s('query')),
    'activityJoin' => ActivityJoinTopic(s('name')),
    'visitorBook' => VisitorBookTopic(listing: b('listing')),
    'cardLoss' => CardLossTopic(unloss: b('unloss')),
    'evaluationFill' => EvaluationFillTopic(listing: b('listing')),
    'evaluationSubmit' => const EvaluationSubmitTopic(),
    'taskCreate' => TaskCreateTopic(s('name')),
    'taskNote' => const TaskNoteTopic(),
    'taskDone' => const TaskDoneTopic(),
    'taskCancel' => TaskCancelTopic(listing: b('listing')),
    _ => const UnknownTopic(),
  };
}

// ---------------------------------------------------------------------------
// 组件引用的数据
// ---------------------------------------------------------------------------

Map<String, Object?> _course(CourseEntry c) =>
    {'name': c.name, 'location': c.location, 'from': _date(c.from), 'to': _date(c.to), 'tint': ?c.tint};

CourseEntry _courseOf(Map<String, dynamic> j) => CourseEntry(
      name: j['name'] as String,
      location: j['location'] as String,
      from: _at(j['from']),
      to: _at(j['to']),
      tint: j['tint'] as int?,
    );

Map<String, Object?> _grade(GradeRow r) => {'course': r.course, 'credits': r.credits, 'score': r.score};

GradeRow _gradeOf(Map<String, dynamic> j) =>
    GradeRow(course: j['course'] as String, credits: j['credits'] as num, score: j['score'] as String);

Map<String, Object?> _notice(Notice n) => {
      'id': n.id,
      'articleId': n.articleId,
      'title': n.title,
      'org': n.org,
      'publishedAt': _date(n.publishedAt),
      'pinned': n.pinned,
      'read': n.read,
      'external': ?n.external?.toString(),
    };

Notice _noticeOf(Map<String, dynamic> j) => Notice(
      id: j['id'] as int,
      articleId: j['articleId'] as int,
      title: j['title'] as String,
      org: j['org'] as String,
      publishedAt: _at(j['publishedAt']),
      pinned: j['pinned'] as bool,
      read: j['read'] as bool,
      external: _uri(j['external']),
    );

Map<String, Object?> _matter(HallMatter m) => {
      'id': m.id,
      'name': m.name,
      'departments': m.departments,
      'views': m.views,
      'guide': m.guide,
      ...switch (m) {
        HallFormMatter(:final pcOnly) => {'kind': 'form', 'pcOnly': pcOnly},
        HallLinkMatter(:final url) => {'kind': 'link', 'url': ?url?.toString()},
        HallReserveMatter(:final sourceType, :final listed) => {'kind': 'reserve', 'sourceType': sourceType, 'listed': listed},
      },
    };

HallMatter _matterOf(Map<String, dynamic> j) {
  final id = j['id'] as int;
  final name = j['name'] as String;
  final departments = (j['departments'] as List).cast<String>();
  final views = j['views'] as int;
  final guide = j['guide'] as String;
  return switch (j['kind']) {
    'link' => HallLinkMatter(id: id, name: name, departments: departments, views: views, guide: guide, url: _uri(j['url'])),
    'reserve' => HallReserveMatter(
        id: id,
        name: name,
        departments: departments,
        views: views,
        guide: guide,
        sourceType: j['sourceType'] as int,
        listed: j['listed'] as bool,
      ),
    _ => HallFormMatter(id: id, name: name, departments: departments, views: views, guide: guide, pcOnly: j['pcOnly'] as bool? ?? false),
  };
}

Map<String, Object?> _lngLat(LngLat p) => {'lng': p.lng, 'lat': p.lat};

LngLat _lngLatOf(Object? j) => LngLat(((j as Map)['lng'] as num).toDouble(), (j['lat'] as num).toDouble());

/// 路线上的点：两个一组的数，省地方。
List<double> _points(List<LngLat> points) => [for (final p in points) ...[p.lng, p.lat]];

List<LngLat> _pointsOf(Object? j) {
  final v = (j as List? ?? const []).cast<num>();
  return [for (var i = 0; i + 1 < v.length; i += 2) LngLat(v[i].toDouble(), v[i + 1].toDouble())];
}

Map<String, Object?> _path(AmapPath p) =>
    {'mode': p.mode.name, 'meters': p.meters, 'seconds': p.seconds, 'points': _points(p.points), 'steps': p.steps};

AmapPath _pathOf(Map<String, dynamic> j) => AmapPath(
      mode: TravelMode.values.byName(j['mode'] as String),
      meters: j['meters'] as int,
      seconds: j['seconds'] as int,
      points: _pointsOf(j['points']),
      steps: (j['steps'] as List? ?? const []).cast<String>(),
    );

Map<String, Object?> _transit(TransitRoute r) => {
      'taxiFee': ?r.taxiFee,
      'plans': [
        for (final p in r.plans)
          {
            'seconds': p.seconds,
            'meters': p.meters,
            'walkMeters': p.walkMeters,
            'fee': ?p.fee,
            if (p.night) 'night': true,
            'legs': [
              for (final l in p.legs)
                switch (l) {
                  WalkLeg(:final meters, :final seconds) => {'walk': true, 'meters': meters, 'seconds': seconds, 'points': _points(l.points)},
                  final RideLeg r => {
                      'line': r.line,
                      'toward': ?r.toward,
                      'subway': r.subway,
                      'from': r.from,
                      'to': r.to,
                      'stops': r.stops,
                      'seconds': r.seconds,
                      'points': _points(r.points),
                      'entrance': ?r.entrance,
                      'exit': ?r.exit,
                      'firstAt': ?r.firstAt,
                      'lastAt': ?r.lastAt,
                    },
                },
            ],
          },
      ],
    };

TransitRoute _transitOf(Map<String, dynamic> j) => TransitRoute(
      taxiFee: j['taxiFee'] as String?,
      plans: [
        for (final p in (j['plans'] as List).cast<Map<String, dynamic>>())
          TransitPlan(
            seconds: p['seconds'] as int,
            meters: p['meters'] as int,
            walkMeters: p['walkMeters'] as int,
            fee: p['fee'] as String?,
            night: p['night'] as bool? ?? false,
            legs: [
              for (final l in (p['legs'] as List).cast<Map<String, dynamic>>())
                if (l['walk'] == true)
                  WalkLeg(meters: l['meters'] as int, seconds: l['seconds'] as int, points: _pointsOf(l['points']))
                else
                  RideLeg(
                    line: l['line'] as String,
                    toward: l['toward'] as String?,
                    subway: l['subway'] as bool,
                    from: l['from'] as String,
                    to: l['to'] as String,
                    stops: l['stops'] as int,
                    seconds: l['seconds'] as int,
                    points: _pointsOf(l['points']),
                    entrance: l['entrance'] as String?,
                    exit: l['exit'] as String?,
                    firstAt: l['firstAt'] as String?,
                    lastAt: l['lastAt'] as String?,
                  ),
            ],
          ),
      ],
    );

Map<String, Object?> _weather(AmapWeather w) => {
      'area': w.area,
      'adcode': w.adcode,
      'reportedAt': ?w.reportedAt,
      if (w.now case final WeatherNow n)
        'now': {
          'weather': n.weather,
          'temperature': n.temperature,
          'humidity': ?n.humidity,
          'windDirection': ?n.windDirection,
          'windPower': ?n.windPower,
        },
      'days': [
        for (final d in w.days)
          {
            'date': _date(d.date),
            'dayWeather': d.dayWeather,
            'nightWeather': d.nightWeather,
            'high': d.high,
            'low': d.low,
            'dayWind': ?d.dayWind,
            'dayPower': ?d.dayPower,
          },
      ],
    };

AmapWeather _weatherOf(Map<String, dynamic> j) => AmapWeather(
      area: j['area'] as String,
      adcode: j['adcode'] as String,
      reportedAt: j['reportedAt'] as String?,
      now: switch (j['now']) {
        final Map<String, dynamic> n => WeatherNow(
            weather: n['weather'] as String,
            temperature: n['temperature'] as String,
            humidity: n['humidity'] as String?,
            windDirection: n['windDirection'] as String?,
            windPower: n['windPower'] as String?,
          ),
        _ => null,
      },
      days: [
        for (final d in (j['days'] as List).cast<Map<String, dynamic>>())
          WeatherDay(
            date: _at(d['date']),
            dayWeather: d['dayWeather'] as String,
            nightWeather: d['nightWeather'] as String,
            high: d['high'] as String,
            low: d['low'] as String,
            dayWind: d['dayWind'] as String?,
            dayPower: d['dayPower'] as String?,
          ),
      ],
    );

/// 入口。空间预约的房间带着一整套场馆、规则与当天的时段，记不下也早已过时：换成服务页
/// 的「空间预约」。
Map<String, Object?>? _link(AppLink? link) => switch (link) {
      null => null,
      FeatureLink(:final feature) => {'kind': 'feature', 'feature': feature},
      TimetableLink(:final week) => {'kind': 'timetable', 'week': ?week},
      CardLink() => {'kind': 'card'},
      PayCodeLink() => {'kind': 'payCode'},
      NoticeLink(:final notice) => {'kind': 'notice', 'notice': _notice(notice)},
      MatterLink(:final matter) => {'kind': 'matter', 'matter': _matter(matter)},
      RoomLink() => {'kind': 'feature', 'feature': 'booking'},
      CommunityLink(:final resourceId, :final name, :final category) =>
        {'kind': 'community', 'resourceId': resourceId, 'name': name, 'category': ?category},
      WebLink(:final url, :final title) => {'kind': 'web', 'url': url.toString(), 'title': title},
    };

AppLink? _linkOf(Object? json) {
  if (json is! Map<String, dynamic>) return null;
  return switch (json['kind']) {
    'feature' => FeatureLink(json['feature'] as String),
    'timetable' => TimetableLink(json['week'] as int?),
    'card' => const CardLink(),
    'payCode' => const PayCodeLink(),
    'notice' => NoticeLink(_noticeOf(json['notice'] as Map<String, dynamic>)),
    'matter' => MatterLink(_matterOf(json['matter'] as Map<String, dynamic>)),
    'community' => CommunityLink(json['resourceId'] as int, json['name'] as String, category: json['category'] as String?),
    'web' => WebLink(Uri.parse(json['url'] as String), json['title'] as String),
    _ => null,
  };
}

Map<String, Object?>? _encodeItem(ViewItem item, void Function(String name, Uint8List bytes) putImage) => switch (item) {
      CourseItem(:final course) => {'type': 'course', ..._course(course)},
      EventItem(:final title, :final place, :final from, :final to, :final allDay) =>
        {'type': 'event', 'title': title, 'place': place, 'from': _date(from), 'to': _date(to), 'allDay': allDay},
      ExamItem(:final course, :final time, :final place, :final seat) =>
        {'type': 'exam', 'course': course, 'time': time, 'place': ?place, 'seat': ?seat},
      ReservationItem(:final place, :final status, :final date, :final from, :final to, :final periodText) => {
          'type': 'reservation',
          'place': place,
          'status': status,
          'date': ?_date(date),
          'from': ?from?.inMinutes,
          'to': ?to?.inMinutes,
          'periodText': periodText,
        },
      // 换过去的候选只在当时那一问里有用：不记 swap。
      SpaceItem() => {
          'type': 'space',
          'place': item.place,
          'date': _date(item.date),
          'free': [for (final (a, b) in item.free) [a.inMinutes, b.inMinutes]],
          'platform': item.platform.name,
          'approval': ?item.approval?.name,
          'category': ?item.category,
          'people': ?item.people,
          'address': item.address,
          'page': ?_link(item.page),
        },
      GradeItem(:final term, :final row) => {'type': 'grade', 'term': term, ..._grade(row)},
      BalanceItem(:final cents) => {'type': 'balance', 'cents': cents},
      PowerItem(:final dorm, :final kwh) => {'type': 'power', 'dorm': dorm, 'kwh': kwh},
      NoticeItem(:final notice) => {'type': 'notice', ..._notice(notice)},
      PageItem(:final page) => {
          'type': 'page',
          'url': page.url.toString(),
          'title': page.title,
          'site': ?page.site,
          'date': ?_date(page.date),
          if (page.attachment) 'attachment': true,
        },
      FigureItem(:final image, :final bytes, :final width, :final height) => () {
          final name = '${sha1.convert(bytes)}.img';
          putImage(name, bytes);
          return {
            'type': 'figure',
            'file': name,
            'width': width,
            'height': height,
            'url': image.url.toString(),
            'label': image.label,
            'source': ?image.source,
            'page': ?image.page?.toString(),
          };
        }(),
      PlaceItem() => {
          'type': 'place',
          'name': item.name,
          'location': _lngLat(item.location),
          'kind': ?item.kind,
          'detail': ?item.detail,
          'tel': ?item.tel,
          'openToday': ?item.openToday,
          'distance': ?item.distance,
        },
      RouteItem() => {
          'type': 'route',
          'to': _lngLat(item.to),
          'toName': item.toName,
          'from': _lngLat(item.from),
          'fromName': ?item.fromName,
          'paths': [for (final p in item.paths) _path(p)],
          if (item.transit case final TransitRoute t) 'transit': _transit(t),
        },
      WeatherItem(:final weather) => {'type': 'weather', ..._weather(weather)},
      MatterItem(:final matter) => {'type': 'matter', ..._matter(matter)},
      ApplicationItem(:final application) => {
          'type': 'application',
          'instId': application.instId,
          'appId': application.appId,
          'name': application.name,
          'status': application.status,
          'statusText': application.statusText,
          'node': ?application.node,
          'created': _date(application.created),
          'finished': ?_date(application.finished),
          'viewPage': application.viewPage.toString(),
          'thirdParty': application.thirdParty,
          'revocable': application.revocable,
        },
      ActivityItem(:final name, :final begin, :final end, :final place) =>
        {'type': 'activity', 'name': name, 'begin': _date(begin), 'end': _date(end), 'place': place},
      VisitorItem(:final visitors, :final from, :final to, :final campus, :final status) => {
          'type': 'visitor',
          'visitors': visitors,
          'from': _date(from),
          'to': _date(to),
          'campus': campus,
          'status': status.name,
        },
      EvaluationItem(:final course, :final teacher, :final progress, :final score) =>
        {'type': 'evaluation', 'course': course, 'teacher': teacher, 'progress': progress.name, 'score': ?score},
      BookedItem() ||
      FillingItem() ||
      PendingBookingItem() ||
      PendingActionItem() ||
      ActionResultItem() ||
      DeclarationItem() ||
      TaskItem() ||
      RepairFillItem() ||
      CancelItem() ||
      ConfirmItem() =>
        null,
    };

ViewItem? _decodeItem(Map<String, dynamic> j, Map<String, Uint8List> images) {
  String s(String key) => j[key] as String;
  String? o(String key) => j[key] as String?;
  return switch (j['type']) {
    'course' => CourseItem(_courseOf(j)),
    'event' => EventItem(title: s('title'), place: s('place'), from: _at(j['from']), to: _at(j['to']), allDay: j['allDay'] as bool),
    'exam' => ExamItem(course: s('course'), time: s('time'), place: o('place'), seat: o('seat')),
    'reservation' => ReservationItem(
        place: s('place'),
        status: s('status'),
        date: _parseDate(j['date']),
        from: switch (j['from']) { final int m => Duration(minutes: m), _ => null },
        to: switch (j['to']) { final int m => Duration(minutes: m), _ => null },
        periodText: o('periodText') ?? '',
      ),
    'space' => SpaceItem(
        place: s('place'),
        date: _at(j['date']),
        free: [
          for (final w in (j['free'] as List).cast<List<dynamic>>())
            (Duration(minutes: w[0] as int), Duration(minutes: w[1] as int)),
        ],
        platform: SpacePlatform.values.byName(s('platform')),
        approval: switch (o('approval')) { final String a => ReserveApproval.values.byName(a), _ => null },
        category: o('category'),
        people: o('people'),
        address: o('address') ?? '',
        page: _linkOf(j['page']),
      ),
    'grade' => GradeItem(term: s('term'), row: _gradeOf(j)),
    'balance' => BalanceItem(j['cents'] as int),
    'power' => PowerItem(dorm: s('dorm'), kwh: (j['kwh'] as num).toDouble()),
    'notice' => NoticeItem(_noticeOf(j)),
    'page' => PageItem(CampusPage(
        url: Uri.parse(s('url')),
        title: s('title'),
        site: o('site'),
        date: _parseDate(j['date']),
        attachment: j['attachment'] as bool? ?? false,
      )),
    // 图的文件没了（存储空间里删过）：这一张不画。
    'figure' => switch (images[s('file')]) {
        final Uint8List bytes => FigureItem(
            image: CampusImage(url: Uri.parse(s('url')), label: s('label'), source: o('source'), page: _uri(j['page'])),
            bytes: bytes,
            width: j['width'] as int,
            height: j['height'] as int,
          ),
        null => null,
      },
    'place' => PlaceItem(
        name: s('name'),
        location: _lngLatOf(j['location']),
        kind: o('kind'),
        detail: o('detail'),
        tel: o('tel'),
        openToday: o('openToday'),
        distance: o('distance'),
      ),
    'route' => RouteItem(
        to: _lngLatOf(j['to']),
        toName: s('toName'),
        from: _lngLatOf(j['from']),
        fromName: o('fromName'),
        paths: [for (final p in (j['paths'] as List).cast<Map<String, dynamic>>()) _pathOf(p)],
        transit: switch (j['transit']) { final Map<String, dynamic> t => _transitOf(t), _ => null },
      ),
    'weather' => WeatherItem(_weatherOf(j)),
    'matter' => MatterItem(_matterOf(j)),
    'application' => ApplicationItem(HallApplication(
        instId: j['instId'] as int,
        appId: j['appId'] as int,
        name: s('name'),
        status: j['status'] as int,
        statusText: s('statusText'),
        node: o('node'),
        created: _at(j['created']),
        finished: _parseDate(j['finished']),
        viewPage: Uri.parse(s('viewPage')),
        thirdParty: j['thirdParty'] as bool,
        revocable: j['revocable'] as bool? ?? false,
      )),
    'activity' => ActivityItem(s('name'), begin: _at(j['begin']), end: _at(j['end']), place: s('place')),
    'visitor' => VisitorItem(
        visitors: s('visitors'),
        from: _at(j['from']),
        to: _at(j['to']),
        campus: s('campus'),
        status: VisitorStatus.values.byName(s('status')),
      ),
    'evaluation' => EvaluationItem(
        course: s('course'),
        teacher: s('teacher'),
        progress: EvaluationProgress.values.byName(s('progress')),
        score: o('score'),
      ),
    _ => null,
  };
}

// ---------------------------------------------------------------------------
// 只供看的结果卡
// ---------------------------------------------------------------------------

Map<String, Object?>? _encodeCard(AssistantCard card) => switch (card) {
      CoursesCard(:final day, :final courses, :final notes) =>
        {'type': 'courses', 'day': _date(day), 'courses': [for (final c in courses) _course(c)], 'notes': notes},
      GradesCard(:final term, :final rows, :final gpa, :final pending, :final mayBeWithheld) => {
          'type': 'grades',
          'term': term,
          'rows': [for (final r in rows) _grade(r)],
          'gpa': ?gpa,
          'pending': pending,
          'mayBeWithheld': mayBeWithheld,
        },
      BalanceCard(:final balance, :final dorm, :final kwh) => {'type': 'balance', 'balance': ?balance, 'dorm': ?dorm, 'kwh': ?kwh},
      LocationOffCard() => {'type': 'locationOff'},
      _ => null,
    };

AssistantCard? _decodeCard(Map<String, dynamic> j) => switch (j['type']) {
      'courses' => CoursesCard(
          day: _at(j['day']),
          courses: [for (final c in (j['courses'] as List).cast<Map<String, dynamic>>()) _courseOf(c)],
          notes: (j['notes'] as List).cast<String>(),
        ),
      'grades' => GradesCard(
          term: j['term'] as String,
          rows: [for (final r in (j['rows'] as List).cast<Map<String, dynamic>>()) _gradeOf(r)],
          gpa: j['gpa'] as String?,
          pending: (j['pending'] as List? ?? const []).cast<String>(),
          mayBeWithheld: j['mayBeWithheld'] as bool? ?? false,
        ),
      'balance' => BalanceCard(balance: j['balance'] as int?, dorm: j['dorm'] as String?, kwh: (j['kwh'] as num?)?.toDouble()),
      'locationOff' => const LocationOffCard(),
      _ => null,
    };
