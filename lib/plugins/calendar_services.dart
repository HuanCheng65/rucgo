/// 写进系统日历的日程：一类一个插件，写之前过一遍 [calendarEventList]。
library;

import '../calendar/calendar_plan.dart';
import '../capabilities/campus/common.dart' show local;
import 'agent_services.dart' show ServiceType;
import 'builtin/item_plugin.dart';
import 'data_items.dart';
import 'js_plugin.dart';
import 'kernel.dart';

/// 一类日程的插件，编号是这个加上 [CalendarScope] 的名字。
const calendarPluginPrefix = 'calendar.';

String _scopeId(CalendarScope scope) => scope.name;

/// App 现在往系统日历写哪几类。
const calendarScopes = ListMethod<void, CalendarScope>(
  'calendar.scopes@1',
  id: _scopeId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

typedef CalendarBatch = ({CalendarScope scope, List<PlannedEvent> events});

const calendarEventList = Method<CalendarBatch, List<PlannedEvent>>(
  'calendar.events@1',
  policy: ServicePolicy(timeout: Duration(seconds: 5)),
);

const calendarEventShape = {
  'id': 'string',
  'title': 'string',
  'place': 'string?',
  'notes': {'string': '日程的备注'},
  'start': {'date': '开始，北京时间'},
  'end': {'date': '结束，北京时间'},
  'allDay': 'boolean',
};

final calendarServiceTypes = [
  ServiceType(
    'calendar.events@1',
    describe: '要写进手机系统日历的一类日程，写之前过一遍：courses 课，exams 考试，personal 自己添加的和应用列的。'
        '能去掉、换时间、改标题、地点和备注，不能加新的；要加新的用 provide(\'agenda.events@1\')。只影响系统日历里的样子。',
    args: {
      'scope': {'oneOf': [for (final s in CalendarScope.values) s.name]},
    },
    result: const {
      'list': {'ref': 'CalendarEvent'},
    },
  ),
];

const _offset = Duration(hours: 8);

/// 全天的只看日期，存的不是 UTC 时刻。
DateTime _shown(PlannedEvent e, DateTime t) {
  if (e.allDay) return t;
  final b = t.toUtc().add(_offset);
  return DateTime(b.year, b.month, b.day, b.hour, b.minute, b.second);
}

JsonItem _encode(PlannedEvent e) => {
  'id': e.key,
  'title': e.title,
  if (e.location != null) 'place': e.location,
  'notes': e.notes,
  'start': local(_shown(e, e.start)),
  'end': local(_shown(e, e.end)),
  'allDay': e.allDay,
};

final calendarEventListJs = JsCodec<CalendarBatch, List<PlannedEvent>>(
  method: calendarEventList,
  kept: true,
  encodeArgs: (b) => {'scope': b.scope.name},
  decodeArgs: (_, original) => original,
  encodeResult: (events) => [for (final e in events) _encode(e)],
  decodeResult: (json, inner) => changedItems(
    json,
    itemsById(inner, [for (final e in inner) _encode(e)]),
    (m, original) {
      if (original == null) throw const FormatException('这里不能加新的日程，用 provide(\'agenda.events@1\')');
      final title = m['title'] as String;
      final (start, end) = (DateTime.parse(m['start'] as String), DateTime.parse(m['end'] as String));
      if (title.trim().isEmpty) throw const FormatException('日程的 title 不能是空的');
      if (!end.isAfter(start)) throw FormatException('「$title」的结束要晚于开始');
      DateTime stored(DateTime t) => original.allDay ? t : beijingTime(t, Duration(hours: t.hour, minutes: t.minute, seconds: t.second));
      return PlannedEvent(
        key: original.key,
        title: title,
        location: m['place'] as String?,
        notes: m['notes'] as String? ?? '',
        start: stored(start),
        end: stored(end),
        allDay: original.allDay,
      );
    },
  ),
);

final calendarServiceCodecs = <String, JsHookCodec>{calendarEventList.name: calendarEventListJs};

List<Plugin> calendarPlugins() => [
  ...itemPlugins(calendarPluginPrefix, calendarScopes, CalendarScope.values, open: (s) => s != CalendarScope.personal),
  _CalendarEventsPlugin(),
];

class _CalendarEventsPlugin extends Plugin {
  @override
  String get id => 'app.calendar';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.provide(calendarEventList, (b) => b.events);
}
