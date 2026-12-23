/// [AgendaBook] 存成 JSON 的格式。
///
/// 这是用户自己写的东西，丢了取不回来：读不懂就抛，由上一层如实报错并停止写入，不当成空的。
/// 字段只加不改含义；真要改格式时加 [agendaBookVersion] 并写迁移。
library;

import 'agenda.dart';
import 'book.dart';
import 'repeat.dart';

const agendaBookVersion = 1;

typedef _Json = Map<String, Object?>;

Object encodeBook(AgendaBook book) => {
      'v': agendaBookVersion,
      'nextId': book.nextId,
      'events': [for (final e in book.events.values) _event(e)],
      'todos': [for (final t in book.todos.values) _todo(t)],
      'hidden': [...book.hidden],
      'dismissed': [...book.dismissed],
    };

AgendaBook decodeBook(Object? json) {
  final m = _map(json);
  if (m['v'] != agendaBookVersion) throw FormatException('日程与待办的格式号是 ${m['v']}，这里只认 $agendaBookVersion');
  final events = [for (final e in _list(m['events'])) _eventOf(_map(e))];
  final todos = [for (final t in _list(m['todos'])) _todoOf(_map(t))];
  return AgendaBook(
    nextId: m['nextId']! as int,
    events: {for (final e in events) e.id: e},
    todos: {for (final t in todos) t.id: t},
    hidden: {..._list(m['hidden']).cast<String>()},
    dismissed: {..._list(m['dismissed']).cast<String>()},
  );
}

_Json _map(Object? v) => (v! as Map).cast<String, Object?>();
List<Object?> _list(Object? v) => v == null ? const [] : v as List<Object?>;

/// 空的不写。
_Json _tidy(_Json m) => {
      for (final MapEntry(:key, :value) in m.entries)
        if (value != null && value != false && !(value is List && value.isEmpty)) key: value,
    };

String? _at(DateTime? t) => t?.toIso8601String();
DateTime _time(Object? v) => DateTime.parse(v! as String);
DateTime? _timeOrNull(Object? v) => v == null ? null : _time(v);
int? _minutes(Duration? d) => d?.inMinutes;
Duration? _duration(Object? v) => v == null ? null : Duration(minutes: v as int);

List<_Json> _links(List<AgendaLink> about) => [
      for (final l in about) {'to': l.to, 'title': l.title},
    ];
List<AgendaLink> _linksOf(Object? v) => [
      for (final l in _list(v)) AgendaLink(to: _map(l)['to']! as String, title: _map(l)['title']! as String),
    ];

_Json _event(PersonalEvent e) => _tidy({
      'id': e.id,
      'about': _links(e.about),
      'by': e.by,
      if (e.single case final s?)
        'single': _tidy({
          'title': s.title,
          'place': s.place,
          'start': _at(s.start),
          'end': _at(s.end),
          'allDay': s.allDay,
        }),
      if (e.series case final s?)
        'series': _tidy({
          'until': _at(s.until),
          'segments': [
            for (final g in s.segments)
              _tidy({
                'from': _at(g.from),
                'repeat': _repeat(g.repeat),
                'content': _content(g.content),
                'skipHolidays': g.skipHolidays,
              }),
          ],
          'exceptions': [
            for (final MapEntry(:key, :value) in s.exceptions.entries)
              switch (value) {
                Cancelled() => {'on': _at(key), 'cancelled': true},
                Changed(:final day, :final patch) => _tidy({
                    'on': _at(key),
                    'day': _at(day),
                    'title': patch.title,
                    'place': patch.place,
                    'clock': _minutes(patch.clock),
                    'length': _minutes(patch.length),
                  }),
              },
          ],
        }),
    });

PersonalEvent _eventOf(_Json m) {
  final id = m['id']! as String;
  final about = _linksOf(m['about']);
  final by = m['by'] as String?;
  if (m['single'] case final single?) {
    final s = _map(single);
    return PersonalEvent.single(
      id: id,
      about: about,
      by: by,
      single: SingleEvent(
        title: s['title']! as String,
        place: s['place'] as String?,
        start: _time(s['start']),
        end: _time(s['end']),
        allDay: s['allDay'] == true,
      ),
    );
  }
  final s = _map(m['series']);
  return PersonalEvent.repeating(
    about: about,
    by: by,
    series: EventSeries(
      id: id,
      until: _timeOrNull(s['until']),
      segments: [
        for (final g in _list(s['segments']).map(_map))
          Segment(
            from: _time(g['from']),
            repeat: _repeatOf(_map(g['repeat'])),
            content: _contentOf(_map(g['content'])),
            // 早先写在整个系列上。
            skipHolidays: (g['skipHolidays'] ?? s['skipHolidays']) == true,
          ),
      ],
      exceptions: {
        for (final x in _list(s['exceptions']).map(_map))
          _time(x['on']): x['cancelled'] == true
              ? const Cancelled()
              : Changed(
                  day: _timeOrNull(x['day']),
                  patch: EventPatch(
                    title: x['title'] as String?,
                    place: x['place'] as String?,
                    clock: _duration(x['clock']),
                    length: _duration(x['length']),
                  ),
                ),
      },
    ),
  );
}

_Json _content(EventContent c) => _tidy({
      'title': c.title,
      'place': c.place,
      'clock': _minutes(c.clock),
      'length': _minutes(c.length),
    });
EventContent _contentOf(_Json m) => EventContent(
      title: m['title']! as String,
      place: m['place'] as String?,
      clock: _duration(m['clock']),
      length: _duration(m['length'])!,
    );

_Json _repeat(Repeat r) => switch (r) {
      DailyRepeat(:final start, :final every) => {'kind': 'daily', 'start': _at(start), 'every': every},
      WeeklyRepeat(:final start, :final weekdays, :final every) => {
          'kind': 'weekly',
          'start': _at(start),
          'weekdays': [...weekdays],
          'every': every,
        },
      TermWeeksRepeat(:final firstMonday, :final weeks, :final weekdays) => {
          'kind': 'termWeeks',
          'firstMonday': _at(firstMonday),
          'weeks': [...weeks],
          'weekdays': [...weekdays],
        },
      MonthlyRepeat(:final start, :final day) => {'kind': 'monthly', 'start': _at(start), 'day': day},
    };
Repeat _repeatOf(_Json m) {
  Set<int> ints(String key) => {..._list(m[key]).cast<int>()};
  return switch (m['kind']) {
    'daily' => DailyRepeat(start: _time(m['start']), every: m['every']! as int),
    'weekly' => WeeklyRepeat(start: _time(m['start']), weekdays: ints('weekdays'), every: m['every']! as int),
    'termWeeks' =>
      TermWeeksRepeat(firstMonday: _time(m['firstMonday']), weeks: ints('weeks'), weekdays: ints('weekdays')),
    'monthly' => MonthlyRepeat(start: _time(m['start']), day: m['day']! as int),
    final kind => throw FormatException('不认识的重复规则「$kind」'),
  };
}

/// 截止怎么写成 JSON。别的模块也存截止（要交的材料），写法用同一份。
Map<String, Object?> encodeDue(TodoDue d) => _due(d);
TodoDue decodeDue(Object? json) => _dueOf(_map(json));

_Json _due(TodoDue d) => _tidy({
      'day': _at(d.day),
      'at': _at(d.at),
      if (d.anchor case final a?) 'anchor': {'to': a.to, 'after': _at(a.after), 'lead': _minutes(a.lead)},
    });
TodoDue _dueOf(_Json m) {
  if (_timeOrNull(m['day']) case final day?) return TodoDue.day(day);
  final a = m['anchor'] == null ? null : _map(m['anchor']);
  return TodoDue.at(
    _time(m['at']),
    anchor: a == null
        ? null
        : DueAnchor(to: a['to']! as String, after: _time(a['after']), lead: _duration(a['lead'])!),
  );
}

_Json _todo(PersonalTodo t) => _tidy({
      'id': t.id,
      'title': t.title,
      'due': t.due == null ? null : _due(t.due!),
      'doneAt': _at(t.doneAt),
      'note': t.note,
      'open': t.open,
      'about': _links(t.about),
      'by': t.by,
      'seriesTitle': t.seriesTitle,
      if (t.origin case final o?)
        'origin': _tidy({'kind': o.kind, 'id': o.id, 'quote': o.quote, 'from': o.from, 'sameAs': o.sameAs}),
      if (t.series case final s?)
        'series': _tidy({
          'repeat': _todoRepeat(s.repeat),
          'after': _at(s.after),
          'due': _at(s.due),
          'ended': s.ended,
          'number': s.number,
          if (s.once case final once?) 'once': _tidy({'clock': _minutes(once.clock)}),
          'history': [
            for (final h in s.history)
              _tidy({
                'number': h.number,
                'title': h.title,
                'after': _at(h.after),
                'due': _at(h.due),
                'at': _at(h.at),
                'done': h.done,
              }),
          ],
        }),
    });

PersonalTodo _todoOf(_Json m) {
  final id = m['id']! as String;
  final o = m['origin'] == null ? null : _map(m['origin']);
  final s = m['series'] == null ? null : _map(m['series']);
  return PersonalTodo(
    id: id,
    title: m['title']! as String,
    due: m['due'] == null ? null : _dueOf(_map(m['due'])),
    doneAt: _timeOrNull(m['doneAt']),
    note: m['note'] as String?,
    open: m['open'] as String?,
    about: _linksOf(m['about']),
    by: m['by'] as String?,
    seriesTitle: m['seriesTitle'] as String?,
    origin: o == null
        ? null
        : TodoOrigin(
            kind: o['kind']! as String,
            id: o['id'] as String?,
            quote: o['quote'] as String?,
            from: o['from'] as String?,
            sameAs: o['sameAs'] as String?,
          ),
    series: s == null
        ? null
        : TodoSeries(
            id: id,
            repeat: _todoRepeatOf(_map(s['repeat'])),
            after: _time(s['after']),
            due: _timeOrNull(s['due']),
            ended: s['ended'] == true,
            number: s['number']! as int,
            once: s['once'] == null ? null : (clock: _duration(_map(s['once'])['clock'])),
            history: [
              for (final h in _list(s['history']).map(_map))
                Settled(
                  number: h['number']! as int,
                  title: h['title']! as String,
                  after: _time(h['after']),
                  due: _timeOrNull(h['due']),
                  at: _time(h['at']),
                  done: h['done'] == true,
                ),
            ],
          ),
  );
}

_Json _todoRepeat(TodoRepeat r) => switch (r) {
      ByCalendar(:final repeat, :final until, :final clock) =>
        _tidy({'kind': 'calendar', 'repeat': _repeat(repeat), 'until': _at(until), 'clock': _minutes(clock)}),
      AfterDone(:final days) => {'kind': 'afterDone', 'days': days},
      BeforeEach(:final target) => {'kind': 'beforeEach', 'target': target},
    };
TodoRepeat _todoRepeatOf(_Json m) => switch (m['kind']) {
      'calendar' =>
        ByCalendar(_repeatOf(_map(m['repeat'])), until: _timeOrNull(m['until']), clock: _duration(m['clock'])),
      'afterDone' => AfterDone(m['days']! as int),
      'beforeEach' => BeforeEach(m['target']! as String),
      final kind => throw FormatException('不认识的重复待办「$kind」'),
    };
