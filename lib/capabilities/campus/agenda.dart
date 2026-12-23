/// 日程与待办：读全部，添加、修改、完成、移除应用自己加的。
///
/// 改只经 [agendaChangeProvider]，应用加的在本机记着是谁加的（`by`），别的应用、用户自己加的它都改不了。
/// 这些只改本机、用户随时能改回来，所以不每次确认，靠「待办」「日程」两项权限管。
library;

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart' show EditScope, addDays;
import '../../agenda/school.dart' show schoolEvents;
import '../../events/event_log.dart';
import '../../plugins/agenda_services.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/portal.dart' show scheduleCoursesProvider, scheduleRangeProvider;
import '../capability.dart';
import 'common.dart';

/// 一个应用最多留几件待办、几条日程。
const _most = 200;

/// 一次最多看多少天。
const _maxDays = 31;

List<Capability> agendaCapabilities(CampusData data, EventLog log) {
  Capability one(String name, Consequence consequence, String description,
          Future<Object?> Function(CapabilityCaller caller, Map<String, Object?> a) run) =>
      Capability(
        name: name,
        version: 1,
        consequence: consequence,
        scope: 'agenda',
        description: description,
        run: (caller, a) async {
          try {
            return await run(caller, a);
          } on FormatException catch (e) {
            throw invalid(e.message);
          } on AgendaChangeError catch (e) {
            throw invalid(switch (e.problem) {
              AgendaProblem.notFound => '没有 ${e.id} 这一条，可能已经被用户删除',
              _ => '$e',
            });
          }
        },
      );

  Future<AgendaBook> book() => data.get(agendaBookProvider.future);

  Future<PersonalTodo> ownTodo(CapabilityCaller caller, Map<String, Object?> a) async {
    final id = a.need<String>('id');
    final todo = (await book()).todoOf(id);
    if (todo == null) throw invalid('没有 $id 这件待办，可能已经被用户删除');
    if (todo.by != caller.id) throw invalid('$id 不是这个应用添加的，不能修改');
    return todo;
  }

  Future<PersonalEvent> ownEvent(CapabilityCaller caller, Map<String, Object?> a) async {
    final id = a.need<String>('id');
    final event = (await book()).eventOf(id);
    if (event == null) throw invalid('没有 $id 这条日程，可能已经被用户删除');
    if (event.by != caller.id) throw invalid('$id 不是这个应用添加的，不能修改');
    return event;
  }

  Future<AgendaResult> change(AgendaChange change) async => (await data.read(agendaChangeProvider))([change]);

  return [
    one(
      'agenda.todos.list',
      Consequence.read,
      '用户的待办，包括学校系统里的和要交的作业：{todos: [{id, title, source, due, about, repeats, doneAt, mine, note}], failed}。'
          '默认只给没做完的，按截止排；done 为 true 时只给做完的。due 只有日期的是当天截止，没有截止为 null。'
          'mine 是不是这个应用添加的，note 只有它添加的才有。failed 是没取到的来源。',
      (caller, a) => school(() async {
        final todos = await data.withContainer(readAgendaTodos);
        final stored = await book();
        final done = a.maybe<bool>('done') ?? false;
        return {
          'todos': [
            for (final t in done ? todos.done : todos.open)
              if (stored.todoOf(t.id)?.by == caller.id)
                {...todoJson(t), 'doneAt': _at(t.doneAt), 'mine': true, 'note': t.note}
              else
                {...todoJson(t), 'doneAt': _at(t.doneAt), 'mine': t.source == caller.id, 'note': null},
          ],
          'failed': _failed(todos.sources),
        };
      }),
    ),
    one(
      'agenda.todos.add',
      Consequence.local,
      '往待办里添加一件 {title, due, note}，返回 {id}。due 写 YYYY-MM-DD 或 YYYY-MM-DDTHH:mm，可以不给。',
      (caller, a) async {
        final title = agendaTitle(a['title']), due = agendaDue(a['due']);
        final mine = (await book()).todos.values.where((t) => t.by == caller.id && t.doneAt == null).length;
        if (mine >= _most) throw const CapabilityError(CapabilityError.limited, '这个应用添加的待办太多了，先移除一些');
        final r = await change(AddTodo(title, due: due, note: a.maybe<String>('note'), by: caller.id));
        return {'id': r.added.single};
      },
    ),
    one(
      'agenda.todos.update',
      Consequence.local,
      '修改这个应用添加的一件待办 {id, title, due, note}，没给的不改；due 给 null 是去掉截止。',
      (caller, a) async {
        final todo = await ownTodo(caller, a);
        final due = agendaDue(a['due']);
        Future<void> set(UpdateTodo c) => change(c);
        final repeats = todo.series != null;
        final id = todo.series?.openId ?? todo.id;
        if (a.containsKey('title') || a.containsKey('note')) {
          await set(UpdateTodo(id,
              title: a.containsKey('title') ? agendaTitle(a['title']) : null,
              note: a.maybe<String>('note'),
              scope: repeats ? EditScope.following : null));
        }
        // 用户把它改成重复的以后，截止只挪眼下这一件。
        if (a.containsKey('due')) await set(UpdateTodo(id, due: () => due, scope: repeats ? EditScope.one : null));
        return null;
      },
    ),
    one(
      'agenda.todos.complete',
      Consequence.local,
      '把这个应用添加的一件待办 {id} 标为完成；done 为 false 是恢复成没做完。',
      (caller, a) async {
        final todo = await ownTodo(caller, a);
        final done = a.maybe<bool>('done') ?? true;
        if ((todo.doneAt != null) == done && todo.series == null) return null;
        await change(done ? CompleteTodo(todo.series?.openId ?? todo.id) : ReopenTodo(a.need<String>('id')));
        return null;
      },
    ),
    one(
      'agenda.todos.remove',
      Consequence.local,
      '移除这个应用添加的一件待办 {id}。',
      (caller, a) async {
        final todo = await ownTodo(caller, a);
        await change(RemoveItem(todo.id, scope: todo.series == null ? null : EditScope.all));
        return null;
      },
    ),
    one(
      'agenda.todos.events',
      Consequence.read,
      '这个应用添加的待办被完成（done）、恢复（open）、移除（removed）：'
          '{events: [{id, at, foundAt, todoId, title, status}], latest}。参数 after、filter、limit 同别的事件。',
      (caller, a) async {
        final limit = (a.maybe<num>('limit') ?? 100).toInt().clamp(1, 200);
        final r = await log.after(EventKinds.todo, a.maybe<num>('after')?.toInt(),
            filter: {...?a.maybe<Map<String, Object?>>('filter'), 'by': caller.id}, limit: limit);
        return {
          'events': [
            for (final e in r.events)
              {'id': e.id, 'at': local(e.at), 'foundAt': local(e.foundAt), ...{...e.data}..remove('by')},
          ],
          'latest': r.latest,
        };
      },
    ),
    one(
      'agenda.events.list',
      Consequence.read,
      '从 from（默认今天）起 days 天（默认 7，最多 $_maxDays）的全部日程，按开始时间排：课、考试、预约、校历、自己添加的。'
          '{events: [{id, title, source, kind, start, end, allDay, place, busy, mine}], failed}。时间是本地时间，全天的只写日期、'
          'end 是最后一天。busy 为 false 的不占时间（校历）。failed 是没取到的来源，课取不到直接报错。',
      (caller, a) => school(() async {
        final from = dateArg(a, 'from', today);
        final days = (a.maybe<num>('days') ?? 7).toInt().clamp(1, _maxDays);
        final range = (from: from, to: addDays(from, days - 1));
        final portal = data.get(scheduleRangeProvider(range).future);
        final names = data.get(scheduleCoursesProvider.future).then(
            (m) => {for (final MapEntry(:key, :value) in m.entries) key: value.course}, onError: (_) => <String, String>{});
        final others = data.withContainer((c) => readAgendaOthers(c, range));
        // 三样一起取，先报课的错。
        await Future.wait([portal, names, others]);
        final stored = await book();
        final events = [...schoolEvents(await portal, courseNames: await names), ...(await others).events]
          ..sort((x, y) => x.start.compareTo(y.start));
        return {
          'events': [
            for (final e in events)
              {
                ...eventJson(e),
                'busy': e.busy,
                'mine': e.source == caller.id || stored.eventOf(e.id)?.by == caller.id,
              },
          ],
          'failed': _failed((await others).sources),
        };
      }),
    ),
    one(
      'agenda.events.add',
      Consequence.local,
      '往日程里添加一条 {title, start, end, allDay, place}，返回 {id}。start、end 写 YYYY-MM-DDTHH:mm，end 不给按一小时算；'
          '全天的写 YYYY-MM-DD，end 是最后一天。',
      (caller, a) async {
        final title = agendaTitle(a['title']), span = agendaSpan(a);
        if ((await book()).events.values.where((e) => e.by == caller.id).length >= _most) {
          throw const CapabilityError(CapabilityError.limited, '这个应用添加的日程太多了，先移除一些');
        }
        final r = await change(AddEvent(
          SingleEvent(title: title, start: span.start, end: span.end, allDay: span.allDay, place: a.maybe<String>('place')),
          by: caller.id,
        ));
        return {'id': r.added.single};
      },
    ),
    one(
      'agenda.events.update',
      Consequence.local,
      '修改这个应用添加的一条日程 {id, title, start, end, allDay, place}，没给的不改；改时间要把 start 和 end 一起给。'
          'place 给空字符串是去掉地点。',
      (caller, a) async {
        final event = await ownEvent(caller, a);
        final id = a.need<String>('id');
        final span = a['start'] == null ? null : agendaSpan(a);
        await change(UpdateEvent(
          id,
          title: a.containsKey('title') ? agendaTitle(a['title']) : null,
          place: a.maybe<String>('place'),
          start: span?.start,
          end: span?.end,
          allDay: span?.allDay,
          // 用户把它改成重复的以后，只改这一次。
          scope: event.series == null ? null : EditScope.one,
        ));
        return null;
      },
    ),
    one(
      'agenda.events.remove',
      Consequence.local,
      '移除这个应用添加的一条日程 {id}。',
      (caller, a) async {
        final event = await ownEvent(caller, a);
        await change(RemoveItem(event.id, scope: event.series == null ? null : EditScope.all));
        return null;
      },
    ),
  ];
}

String? _at(DateTime? at) => at == null ? null : local(at);

List<String> _failed(List<SourceState> sources) => [
      for (final s in sources)
        if (s.status == SourceStatus.failed) s.source,
    ];

/// 应用添加的待办，从 [old] 到 [now] 有哪些被完成、恢复、移除。键由内容定：前台、后台各看到一次也
/// 只记一条。
List<EventDraft> todoDrafts(AgendaBook old, AgendaBook now, DateTime at) {
  final out = <EventDraft>[];
  void add(PersonalTodo t, String id, String title, String status, DateTime when) => out.add((
        key: '$id:$status:${when.millisecondsSinceEpoch}',
        at: when,
        // 重复的一件里做完哪一次都写它自己的编号，与添加时返回的一致。
        data: {'todoId': t.id, 'title': title, 'status': status, 'by': t.by},
      ));
  for (final was in old.todos.values) {
    if (!(was.by?.startsWith('app:') ?? false)) continue;
    final t = now.todos[was.id];
    if (t == null) {
      out.add((key: '${was.id}:removed', at: at, data: {'todoId': was.id, 'title': was.title, 'status': 'removed', 'by': was.by}));
      continue;
    }
    final before = {for (final i in was.items()) if (i.done) i.id: i};
    final after = {for (final i in t.items()) if (i.done) i.id: i};
    for (final i in after.values) {
      if (!before.containsKey(i.id)) add(t, i.id, i.title, 'done', i.doneAt!);
    }
    for (final i in before.values) {
      if (!after.containsKey(i.id)) add(t, i.id, i.title, 'open', i.doneAt!);
    }
  }
  return out;
}
