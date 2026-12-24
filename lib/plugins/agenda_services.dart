/// 日程与待办的列表服务：迷你应用往里列自己的几条（provide），或改 App 给的（after）。
///
/// 待办页、日程页、磁贴、Remi 读的都是过了这里的（见 state/agenda.dart）。提醒、桌面小组件、系统
/// 日历只看存在本机的，那些时候应用不一定跑得起来：应用列的存了一份给它们（见 state/app_agenda.dart），
/// 应用改 App 给的那些不算。
///
/// 应用拿到的不含原文、发件人与备注，那些可能是一封邮件里的话。改过的只收标题、时间、地点，
/// 编号、来源、能做什么照原样写回去；存着的不变，停用应用就恢复。
library;

import '../agenda/agenda.dart';
import '../agenda/repeat.dart' show addDays, dateOf;
import '../capabilities/campus/common.dart' show local, ymd;
import 'hook_trial.dart' show AskedData;
import 'js_list_codec.dart';
import 'js_plugin.dart' show JsHookCodec;
import 'kernel.dart';

const _policy = ServicePolicy(provide: Trust.user);

String _id(AgendaItem item) => item.id;

/// 没做完的待办，参数是 App 自己汇总的那些。
const agendaTodoList = ListMethod<List<AgendaTodo>, AgendaTodo>('agenda.todos@1', id: _id, policy: _policy);

/// 从哪天到哪天（含）的日程。
typedef AgendaRange = ({DateTime from, DateTime to});

/// 考试、预约与自己添加的日程。课在 data.timetable@1、data.schedule@1 里改。
const agendaEventList =
    ListMethod<({AgendaRange range, List<AgendaEvent> events}), AgendaEvent>('agenda.events@1', id: _id, policy: _policy);

/// App 自己的那些：汇总好了当参数传进来。
class BuiltinAgendaPlugin extends Plugin {
  BuiltinAgendaPlugin({this.asked});

  /// 记下每次的输入，试跑应用的改动用。
  final AskedData? asked;

  @override
  String get id => 'app.agenda';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..contribute(agendaTodoList, (todos) {
      asked?.list(agendaTodoList, agendaTodoJs, todos);
      return todos;
    })
    ..contribute(agendaEventList, (request) {
      asked?.list(agendaEventList, agendaEventJs, request);
      return request.events;
    });
}

final agendaTodoJs = JsListCodec<List<AgendaTodo>, AgendaTodo>(
  method: agendaTodoList,
  encodeArgs: (_) => const <String, Object?>{},
  encodeItem: todoJson,
  decodeItem: _todo,
);

final agendaEventJs = JsListCodec<({AgendaRange range, List<AgendaEvent> events}), AgendaEvent>(
  method: agendaEventList,
  encodeArgs: (r) => {'from': ymd(r.range.from), 'to': ymd(r.range.to)},
  encodeItem: eventJson,
  decodeItem: _event,
);

final agendaServiceCodecs = <String, JsHookCodec>{
  agendaTodoList.name: agendaTodoJs,
  agendaEventList.name: agendaEventJs,
};

/// 截止写成文字：只有哪天的是 YYYY-MM-DD，有钟点的带上。
String? dueJson(TodoDue? due) => switch (due) {
  null => null,
  TodoDue(:final at?) => local(at),
  TodoDue(:final day) => ymd(day!),
};

Map<String, Object?> todoJson(AgendaTodo t) => {
  'id': t.id,
  'title': t.title,
  'source': t.source,
  'due': dueJson(t.due),
  'about': [for (final l in t.about) l.title],
  'repeats': t.repeats,
  if (t.done) 'done': true,
};

Map<String, Object?> eventJson(AgendaEvent e) => {
  'id': e.id,
  'title': e.title,
  'source': e.source,
  'kind': e.kind.name,
  'start': e.allDay ? ymd(e.start) : local(e.start),
  'end': e.allDay ? ymd(addDays(e.end, -1)) : local(e.end),
  'allDay': e.allDay,
  if (!e.endKnown) 'endUnknown': true,
  'place': e.place,
};

final _day = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// 应用写的时刻。带时区的（Date 转成 JSON 是这样）换成本地时间。
DateTime agendaTime(Object? value, String name) {
  final at = value is String ? DateTime.tryParse(value) : null;
  if (at == null) throw FormatException('$name 要写成 YYYY-MM-DD 或 YYYY-MM-DDTHH:mm，收到的是 $value');
  return at.isUtc ? at.toLocal() : at;
}

/// 应用写的截止：只有日期的是那一天。
TodoDue? agendaDue(Object? value) {
  if (value == null) return null;
  final at = agendaTime(value, 'due');
  return _day.hasMatch(value as String) ? TodoDue.day(at) : TodoDue.at(at);
}

String agendaTitle(Object? value) {
  final title = value is String ? value.trim() : '';
  if (title.isEmpty) throw const FormatException('title 要写做什么');
  return title.length > 200 ? title.substring(0, 200) : title;
}

String? _placeOf(Object? value) => value is String && value.trim().isNotEmpty ? value.trim() : null;

/// 起止。全天的 end 写最后一天（含），不写就是当天；有钟点的不写按一小时算。
({DateTime start, DateTime end, bool allDay}) agendaSpan(Map<String, Object?> json) {
  final start = agendaTime(json['start'], 'start');
  final end = json['end'] == null ? null : agendaTime(json['end'], 'end');
  final allDay = json['allDay'] is bool ? json['allDay']! as bool : _day.hasMatch(json['start']! as String);
  final span = allDay
      ? (start: dateOf(start), end: addDays(dateOf(end ?? start), 1), allDay: true)
      : (start: start, end: end ?? start.add(const Duration(hours: 1)), allDay: false);
  if (span.end.isBefore(span.start) || (allDay && span.end == span.start)) {
    throw const FormatException('end 不能早于 start');
  }
  return span;
}

/// 应用自己给的编号前面写上是哪个应用。
String _appId(Object? id, String app) {
  if ((id is! String || id.isEmpty) && id is! num) throw const FormatException('每一条都要有 id，同一件事每次给同一个');
  return '$app:$id';
}

AgendaTodo _todo(Map<String, Object?> json, AgendaTodo? original, String app) {
  final title = agendaTitle(json['title']);
  if (original == null) {
    return AgendaTodo(
      id: _appId(json['id'], app),
      title: title,
      source: app,
      due: agendaDue(json['due']),
      // 点开去这个应用。
      open: app,
      can: const {AgendaCan.hide},
    );
  }
  return AgendaTodo(
    id: original.id,
    title: title,
    source: original.source,
    about: original.about,
    open: original.open,
    openId: original.openId,
    details: original.details,
    can: original.can,
    repeats: original.repeats,
    // 没改截止就留着原来那个：它可能是跟着课走的。
    due: json['due'] == dueJson(original.due) ? original.due : agendaDue(json['due']),
    note: original.note,
    origin: original.origin,
    doneAt: original.doneAt,
    lapsed: original.lapsed,
    change: (app: app, before: original.change?.before ?? original),
  );
}

AgendaEvent _event(Map<String, Object?> json, AgendaEvent? original, String app) {
  final title = agendaTitle(json['title']);
  final span = agendaSpan(json);
  if (original == null) {
    return AgendaEvent(
      id: _appId(json['id'], app),
      title: title,
      source: app,
      kind: EventKind.other,
      start: span.start,
      end: span.end,
      allDay: span.allDay,
      place: _placeOf(json['place']),
      open: app,
    );
  }
  return AgendaEvent(
    id: original.id,
    title: title,
    source: original.source,
    kind: original.kind,
    start: span.start,
    end: span.end,
    allDay: span.allDay,
    // 应用改了结束时间，那就是有了。
    endKnown: original.endKnown || span.end != original.end,
    place: _placeOf(json['place']),
    series: original.series,
    original: original.original,
    tentative: original.tentative,
    busy: original.busy,
    about: original.about,
    open: original.open,
    openId: original.openId,
    details: original.details,
    can: original.can,
    repeats: original.repeats,
    change: (app: app, before: original.change?.before ?? original),
  );
}

const _title = {'string': '做什么、什么事，简短的一句'};
const _source = {'string': '从哪里来：personal 是用户自己添加的，handin 与 obe 是要交的作业，evaluation 是评教，fees 是欠费，repair 是退回的报修，exams、bookings 是学校的，app:编号 是迷你应用的'};
const _due = {
  'optional': {'string': '截止：YYYY-MM-DD，有钟点的写 YYYY-MM-DDTHH:mm'},
};
const _start = {'string': 'YYYY-MM-DDTHH:mm:ss 本地时间；全天的是 YYYY-MM-DD'};
const _place = {
  'optional': {'string': '地点'},
};

const agendaTodoShape = {
  'id': 'string',
  'title': _title,
  'source': _source,
  'due': _due,
  'about': {'list': 'string'},
  'repeats': {'boolean': '是重复的一件里的一次'},
  'done': {'optional': {'boolean': '已经完成；没完成的不带'}},
};

const agendaEventShape = {
  'id': 'string',
  'title': _title,
  'source': _source,
  'kind': {
    'oneOf': ['course', 'exam', 'booking', 'activity', 'visitor', 'calendar', 'other'],
  },
  'start': _start,
  'end': {'string': '同 start；全天的是最后一天（含）'},
  'allDay': 'boolean',
  'endUnknown': {'optional': {'boolean': '只知道几点开始（考试），end 是预留到几点；知道结束时间的不带'}},
  'place': _place,
};

const _givenId = {'string': '应用自己的编号，同一件事每次给同一个'};

const givenTodoShape = {'id': _givenId, 'title': _title, 'due': _due};

const givenEventShape = {
  'id': _givenId,
  'title': _title,
  'start': _start,
  'end': {
    'optional': {'string': '不写按一小时算；全天的写最后一天（含）'},
  },
  'allDay': {'optional': 'boolean'},
  'place': _place,
};
