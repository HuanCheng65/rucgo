/// 存在本机的日程与待办，以及对学校来源的隐藏记录。
///
/// [AgendaBook] 不可变，改动只有 [AgendaBook.apply] 一个出口：一组修改要么全部生效、要么都不生效，
/// 同时交回撤销用的反向修改。这里是纯计算，存盘在 `state/agenda.dart`，存的格式在
/// `book_json.dart`。
library;

import 'agenda.dart';
import 'repeat.dart';

/// 只有一次的日程。
class SingleEvent {
  const SingleEvent({required this.title, required this.start, required this.end, this.place, this.allDay = false});

  final String title;
  final String? place;

  /// 全天的是第一天零点到最后一天的后一天零点。
  final DateTime start;
  final DateTime end;
  final bool allDay;
}

/// 存在本机的一个日程：只有一次的，或重复的，二者有其一。
class PersonalEvent {
  const PersonalEvent.single({required this.id, required SingleEvent this.single, this.about = const [], this.by})
      : series = null;

  PersonalEvent.repeating({required EventSeries this.series, this.about = const [], this.by})
      : id = series.id,
        single = null;

  final String id;
  final SingleEvent? single;
  final EventSeries? series;
  final List<AgendaLink> about;

  /// 谁添加的：`remi`、`app:应用编号`，用户自己添加的为 null。
  final String? by;

  PersonalEvent _with({SingleEvent? single, EventSeries? series}) => single != null
      ? PersonalEvent.single(id: id, single: single, about: about, by: by)
      : PersonalEvent.repeating(series: series!, about: about, by: by);

  /// [from] 到 [to]（含）这几天里的。
  List<AgendaEvent> between(DateTime from, DateTime to, {Set<DateTime> holidays = const {}}) {
    if (single case final s?) {
      final e = _event(id, s.title, s.place, s.start, s.end, s.allDay);
      return [if (s.start.isBefore(addDays(to, 1)) && (s.end.isAfter(from) || s.start == from)) e];
    }
    return [
      for (final o in series!.between(from, to, holidays: holidays))
        _event(o.id, o.content.title, o.content.place, o.start, o.end, o.content.clock == null,
            series: id, original: o.original),
    ];
  }

  AgendaEvent _event(String id, String title, String? place, DateTime start, DateTime end, bool allDay,
          {String? series, DateTime? original}) =>
      AgendaEvent(
        id: id,
        title: title,
        source: AgendaSource.personal,
        kind: EventKind.other,
        start: start,
        end: end,
        allDay: allDay,
        place: place == null || place.isEmpty ? null : place,
        series: series,
        original: original,
        repeats: series != null,
        about: about,
        can: const {AgendaCan.edit, AgendaCan.remove},
      );
}

/// 存在本机的一件待办。重复的那种，[title]、[due] 说的是眼下这一件。
class PersonalTodo {
  const PersonalTodo({
    required this.id,
    required this.title,
    this.due,
    this.doneAt,
    this.note,
    this.origin,
    this.open,
    this.about = const [],
    this.by,
    this.series,
    this.seriesTitle,
  });

  final String id;
  final String title;

  /// 重复的不用它，截止在 [series] 里，见 [currentDue]。
  final TodoDue? due;
  final DateTime? doneAt;
  final String? note;
  final TodoOrigin? origin;
  final String? open;
  final List<AgendaLink> about;
  final String? by;
  final TodoSeries? series;

  /// 眼下这一件单独改过名字时，之后各件叫什么。
  final String? seriesTitle;

  TodoDue? get currentDue {
    final s = series;
    if (s == null) return due;
    final d = s.due;
    if (d == null) return null;
    return switch (s.repeat) {
      ByCalendar(:final clock?) => TodoDue.at(d.add(clock)),
      BeforeEach(:final target) => TodoDue.at(d, anchor: DueAnchor(to: target, after: s.after)),
      _ => TodoDue.day(dateOf(d)),
    };
  }

  /// 眼下这一件，以及做完过的。
  List<AgendaTodo> items() {
    final s = series;
    AgendaTodo item(String id, String title, TodoDue? due, DateTime? doneAt, Set<AgendaCan> can) => AgendaTodo(
          id: id,
          title: title,
          source: AgendaSource.personal,
          due: due,
          doneAt: doneAt,
          note: note,
          origin: origin,
          open: open,
          about: about,
          repeats: s != null,
          can: can,
        );
    const all = {AgendaCan.complete, AgendaCan.edit, AgendaCan.remove};
    if (s == null) return [item(id, title, due, doneAt, all)];
    return [
      if (s.openId case final open?) item(open, title, currentDue, null, all),
      for (final h in s.history)
        if (h.done)
          item('$id/${h.number}', h.title, h.due == null ? null : TodoDue.day(dateOf(h.due!)), h.at,
              // 只有最近一件能取消完成。
              {if (h == s.history.last) AgendaCan.complete}),
    ];
  }

  PersonalTodo copyWith({
    String? title,
    TodoDue? Function()? due,
    DateTime? Function()? doneAt,
    String? note,
    List<AgendaLink>? about,
    TodoSeries? series,
    String? Function()? seriesTitle,
  }) =>
      PersonalTodo(
        id: id,
        title: title ?? this.title,
        due: due == null ? this.due : due(),
        doneAt: doneAt == null ? this.doneAt : doneAt(),
        note: note ?? this.note,
        origin: origin,
        open: open,
        about: about ?? this.about,
        by: by,
        series: series ?? this.series,
        seriesTitle: seriesTitle == null ? this.seriesTitle : seriesTitle(),
      );
}

/// 一项修改。
sealed class AgendaChange {
  const AgendaChange();
}

class AddEvent extends AgendaChange {
  const AddEvent(this.event, {this.about = const [], this.repeat, this.until, this.skipHolidays = false, this.by});

  final SingleEvent event;
  final List<AgendaLink> about;

  /// 重复的话是什么规则，[event] 是其中的第一次。
  final Repeat? repeat;
  final DateTime? until;
  final bool skipHolidays;
  final String? by;
}

/// 改一条日程。没给的不改；[place] 给空串是去掉地点。
///
/// 重复的必须写明 [scope]。时间只在「仅此次」里能挪到另一天，要换到别的日子重复用
/// [RescheduleEvent]。
class UpdateEvent extends AgendaChange {
  const UpdateEvent(this.id, {this.title, this.place, this.start, this.end, this.allDay, this.scope});

  final String id;
  final String? title;
  final String? place;
  final DateTime? start;
  final DateTime? end;
  final bool? allDay;
  final EditScope? scope;
}

/// 从 [id] 这一次起换重复规则。
class RescheduleEvent extends AgendaChange {
  const RescheduleEvent(this.id, this.repeat, {this.until});

  final String id;
  final Repeat repeat;
  final DateTime? until;
}

class AddTodo extends AgendaChange {
  const AddTodo(this.title,
      {this.due, this.about = const [], this.note, this.origin, this.open, this.repeat, this.by, this.again = false});

  final String title;

  /// 重复的话是第一件的截止；跟着日程走的不用给。
  final TodoDue? due;
  final List<AgendaLink> about;
  final String? note;
  final TodoOrigin? origin;
  final String? open;
  final TodoRepeat? repeat;
  final String? by;

  /// 用户自己要加的：同一来处的以前移除过也照加。
  final bool again;
}

/// 改一件待办。没给的不改；[due] 包一层，才分得清「不改」与「去掉截止」。
///
/// 重复的必须写明 [scope]，只有 one 与 following：做完的不改。截止只能改眼下这一件。
class UpdateTodo extends AgendaChange {
  const UpdateTodo(this.id, {this.title, this.due, this.note, this.scope});

  final String id;
  final String? title;
  final TodoDue? Function()? due;
  final String? note;
  final EditScope? scope;
}

class CompleteTodo extends AgendaChange {
  const CompleteTodo(this.id);

  final String id;
}

class ReopenTodo extends AgendaChange {
  const ReopenTodo(this.id);

  final String id;
}

/// 跳过重复待办眼下这一件。
class SkipTodo extends AgendaChange {
  const SkipTodo(this.id);

  final String id;
}

/// 移除一条日程或一件待办。重复的必须写明 [scope]；重复待办的 one 就是跳过，用 [SkipTodo]。
class RemoveItem extends AgendaChange {
  const RemoveItem(this.id, {this.scope});

  final String id;
  final EditScope? scope;
}

/// 隐藏学校来源的一条。它在学校那边办没办完不受影响。
class HideItem extends AgendaChange {
  const HideItem(this.id);

  final String id;
}

class UnhideItem extends AgendaChange {
  const UnhideItem(this.id);

  final String id;
}

/// 撤销：把碰过的几条换回原来的样子，原来没有的去掉。别的不动，所以中间又改了别的也
/// 不会丢。
class RestoreItems extends AgendaChange {
  const RestoreItems({this.events = const {}, this.todos = const {}, this.hidden = const {}, this.dismissed = const {}});

  final Map<String, PersonalEvent?> events;
  final Map<String, PersonalTodo?> todos;
  final Map<String, bool> hidden;
  final Map<String, bool> dismissed;
}

enum AgendaProblem {
  /// 本机没有这一条（学校来源的改不了，也是这一种）。
  notFound,

  /// 改重复的一件没说改哪几次。
  scopeNeeded,

  /// 这样改不成立，如把重复的全部挪到另一天。
  notAllowed,

  /// 移除过的同一封邮件、同一条通知，不再加回来。
  dismissed,
}

class AgendaChangeError implements Exception {
  const AgendaChangeError(this.problem, this.id);

  final AgendaProblem problem;
  final String id;

  @override
  String toString() => '改不了 $id：${problem.name}';
}

class AgendaResult {
  const AgendaResult({required this.book, required this.undo, required this.added, required this.dropped});

  final AgendaBook book;

  /// 照次序做一遍就退回原样。
  final List<AgendaChange> undo;

  /// 新添加的编号，按修改的次序。
  final List<String> added;

  /// 换重复规则后没有了的那几次（原定日期）。
  final List<DateTime> dropped;
}

/// [to] 这门课或这一串日程已知的开始时刻。
typedef StartsOf = Iterable<DateTime> Function(String to);

class AgendaBook {
  const AgendaBook({
    this.nextId = 1,
    this.events = const {},
    this.todos = const {},
    this.hidden = const {},
    this.dismissed = const {},
  });

  /// 下一个编号。只增不减，撤销了也不回退：用过的编号不会指到另一件事上。
  final int nextId;
  final Map<String, PersonalEvent> events;
  final Map<String, PersonalTodo> todos;

  /// 隐藏了的学校来源条目。
  final Set<String> hidden;

  /// 移除过的来处（[TodoOrigin.id]）。
  final Set<String> dismissed;

  /// `personal:12/2026-10-13` 拆成系列编号与后面那一段。编号只在这里拆。
  static (String, String?) split(String id) {
    final at = id.lastIndexOf('/');
    return at < 0 ? (id, null) : (id.substring(0, at), id.substring(at + 1));
  }

  /// 照次序做完 [changes]。哪一项不成立就抛 [AgendaChangeError]，一项都不生效。
  AgendaResult apply(List<AgendaChange> changes, {required DateTime now, required StartsOf starts}) =>
      _Edit(this, now, starts).run(changes);
}

/// 有没有截止要跟着日程算的（下次课前、每次课前）。
bool followsEvents(AgendaBook book) => book.todos.values.any((t) =>
    t.doneAt == null && (t.due?.anchor != null || t.series?.repeat is BeforeEach));

/// 照 [known] 重算跟着日程走的截止。没有变化就交回同一份。
AgendaBook refreshDues(AgendaBook book, List<AgendaEvent> known, DateTime now) {
  final moved = <String, PersonalTodo>{};
  for (final todo in book.todos.values) {
    if (todo.doneAt != null) continue;
    if (todo.series case TodoSeries(repeat: BeforeEach(:final target)) && final series) {
      final next = series.refreshed(now, startsOf(target, known));
      if (next.due != series.due) moved[todo.id] = todo.copyWith(series: next);
    } else if (todo.due case final due? when due.anchor != null) {
      final next = due.resolved(known, now: now);
      if (next.at != due.at) moved[todo.id] = todo.copyWith(due: () => next);
    }
  }
  if (moved.isEmpty) return book;
  return AgendaBook(
    nextId: book.nextId,
    events: book.events,
    todos: Map.unmodifiable({...book.todos, ...moved}),
    hidden: book.hidden,
    dismissed: book.dismissed,
  );
}

/// [known] 里 [to] 这门课、这一串或这一条的开始时刻。
Iterable<DateTime> startsOf(String to, Iterable<AgendaEvent> known) {
  final anchor = DueAnchor(to: to, after: DateTime(0));
  return [
    for (final e in known)
      if (!e.allDay && anchor.matches(e)) e.start,
  ];
}

class _Edit {
  _Edit(this.old, this.now, this.starts)
      : nextId = old.nextId,
        events = {...old.events},
        todos = {...old.todos},
        hidden = {...old.hidden},
        dismissed = {...old.dismissed};

  final AgendaBook old;
  final DateTime now;
  final StartsOf starts;
  int nextId;
  final Map<String, PersonalEvent> events;
  final Map<String, PersonalTodo> todos;
  final Set<String> hidden;
  final Set<String> dismissed;
  final added = <String>[];
  final dropped = <DateTime>[];

  AgendaResult run(List<AgendaChange> changes) {
    changes.forEach(_do);
    Map<String, T?> before<T>(Map<String, T> was, Map<String, T> now) => {
          for (final id in {...was.keys, ...now.keys})
            if (!identical(was[id], now[id])) id: was[id],
        };
    Map<String, bool> flips(Set<String> was, Set<String> now) => {
          for (final id in was.union(now))
            if (was.contains(id) != now.contains(id)) id: was.contains(id),
        };
    return AgendaResult(
      book: AgendaBook(
        nextId: nextId,
        events: Map.unmodifiable(events),
        todos: Map.unmodifiable(todos),
        hidden: Set.unmodifiable(hidden),
        dismissed: Set.unmodifiable(dismissed),
      ),
      undo: [
        RestoreItems(
          events: before(old.events, events),
          todos: before(old.todos, todos),
          hidden: flips(old.hidden, hidden),
          dismissed: flips(old.dismissed, dismissed),
        ),
      ],
      added: added,
      dropped: dropped,
    );
  }

  String _newId() {
    final id = '${AgendaSource.personal}:${nextId++}';
    added.add(id);
    return id;
  }

  Never _fail(AgendaProblem problem, String id) => throw AgendaChangeError(problem, id);

  void _do(AgendaChange change) {
    switch (change) {
      case AddEvent():
        _addEvent(change);
      case UpdateEvent():
        _updateEvent(change);
      case RescheduleEvent(:final id, :final repeat, :final until):
        final (event, series, original) = _occurrence(id);
        final next = series.reschedule(original, repeat, until: until);
        dropped.addAll(next.dropped);
        events[event.id] = event._with(series: next.series);
      case AddTodo():
        _addTodo(change);
      case UpdateTodo():
        _updateTodo(change);
      case CompleteTodo(:final id):
        final todo = _openTodo(id);
        todos[todo.id] = todo.series == null ? todo.copyWith(doneAt: () => now) : _settled(todo, done: true);
      case SkipTodo(:final id):
        final todo = _openTodo(id);
        if (todo.series == null) _fail(AgendaProblem.notAllowed, id);
        todos[todo.id] = _settled(todo, done: false);
      case ReopenTodo(:final id):
        _reopen(id);
      case RemoveItem(:final id, :final scope):
        _remove(id, scope);
      case HideItem(:final id):
        hidden.add(id);
      case UnhideItem(:final id):
        hidden.remove(id);
      case RestoreItems():
        void put<T>(Map<String, T> into, Map<String, T?> from) =>
            from.forEach((id, was) => was == null ? into.remove(id) : into[id] = was);
        void flip(Set<String> into, Map<String, bool> from) =>
            from.forEach((id, was) => was ? into.add(id) : into.remove(id));
        put(events, change.events);
        put(todos, change.todos);
        flip(hidden, change.hidden);
        flip(dismissed, change.dismissed);
    }
  }

  void _addEvent(AddEvent change) {
    final e = change.event;
    if (e.end.isBefore(e.start)) throw ArgumentError('日程的结束早于开始');
    final id = _newId();
    final repeat = change.repeat;
    if (repeat == null) {
      events[id] = PersonalEvent.single(id: id, single: e, about: change.about, by: change.by);
      return;
    }
    final day = dateOf(e.start);
    events[id] = PersonalEvent.repeating(
      about: change.about,
      by: change.by,
      series: EventSeries(
        id: id,
        until: change.until,
        skipHolidays: change.skipHolidays,
        segments: [
          Segment(
            from: day,
            repeat: repeat,
            content: EventContent(
              title: e.title,
              place: e.place,
              clock: e.allDay ? null : _clock(e.start),
              length: _length(e.start, e.end, allDay: e.allDay),
            ),
          ),
        ],
      ),
    );
  }

  static Duration _clock(DateTime t) => Duration(hours: t.hour, minutes: t.minute);

  /// 多长。全天的按天数算，免得手机时区有夏令时的时候差一小时。
  static Duration _length(DateTime start, DateTime end, {required bool allDay}) =>
      allDay ? Duration(days: daysBetween(start, end)) : end.difference(start);

  /// [id] 说的是重复日程里的哪一次。
  (PersonalEvent, EventSeries, DateTime) _occurrence(String id) {
    final (base, part) = AgendaBook.split(id);
    final event = events[base] ?? _fail(AgendaProblem.notFound, id);
    final series = event.series;
    if (series == null) _fail(AgendaProblem.notAllowed, id);
    final original = part == null ? null : DateTime.tryParse(part);
    if (original == null || !series.scheduled(original)) _fail(AgendaProblem.notFound, id);
    return (event, series, original);
  }

  void _updateEvent(UpdateEvent change) {
    final id = change.id;
    final event = events[AgendaBook.split(id).$1] ?? _fail(AgendaProblem.notFound, id);
    if (event.single case final s?) {
      final start = change.start ?? s.start;
      // 只给了开始，时长不变。
      final end = change.end ?? start.add(s.end.difference(s.start));
      if (end.isBefore(start)) throw ArgumentError('日程的结束早于开始');
      events[event.id] = event._with(
        single: SingleEvent(
          title: change.title ?? s.title,
          place: change.place ?? s.place,
          start: start,
          end: end,
          allDay: change.allDay ?? s.allDay,
        ),
      );
      return;
    }
    final (_, series, original) = _occurrence(id);
    final scope = change.scope ?? _fail(AgendaProblem.scopeNeeded, id);
    // 单独取消了的那次不在表上，也就改不到。
    final now = series.between(original, original).where((o) => o.original == original).firstOrNull ??
        series.between(addDays(original, -366), addDays(original, 366)).where((o) => o.original == original).firstOrNull ??
        _fail(AgendaProblem.notFound, id);
    if (change.allDay != null && change.allDay != (now.content.clock == null)) _fail(AgendaProblem.notAllowed, id);
    final start = change.start ?? now.start;
    final end = change.end ?? start.add(now.end.difference(now.start));
    if (end.isBefore(start)) throw ArgumentError('日程的结束早于开始');
    final allDay = now.content.clock == null;
    final patch = EventPatch(
      title: change.title,
      place: change.place,
      clock: allDay || start == now.start ? null : _clock(start),
      length: end.difference(start) == now.end.difference(now.start) ? null : _length(start, end, allDay: allDay),
    );
    final day = dateOf(start);
    if (scope != EditScope.one) {
      if (day != dateOf(now.start)) _fail(AgendaProblem.notAllowed, id);
      events[event.id] = event._with(series: series.edit(original, patch, scope));
      return;
    }
    final before = series.exceptions[original];
    events[event.id] = event._with(
      series: series.withOne(
        original,
        Changed(day: day == original ? null : day, patch: before is Changed ? before.patch.merged(patch) : patch),
      ),
    );
  }

  void _addTodo(AddTodo change) {
    final from = change.origin?.id;
    if (from != null && dismissed.contains(from)) {
      if (!change.again) _fail(AgendaProblem.dismissed, from);
      dismissed.remove(from);
    }
    final id = _newId();
    final repeat = change.repeat;
    final due = change.due;
    todos[id] = PersonalTodo(
      id: id,
      title: change.title,
      due: repeat == null ? due : null,
      note: change.note,
      origin: change.origin,
      open: change.open,
      about: change.about,
      by: change.by,
      series: repeat == null
          ? null
          : TodoSeries(
              id: id,
              repeat: repeat,
              after: now,
              due: repeat is BeforeEach ? null : due?.date,
            ).refreshed(now, repeat is BeforeEach ? starts(repeat.target) : const []),
    );
  }

  /// [id] 说的是一件没做完的待办。重复的要正是眼下这一件：做完过的编号不能拿来再做一次。
  PersonalTodo _openTodo(String id) {
    final todo = todos[AgendaBook.split(id).$1];
    if (todo == null || todo.doneAt != null || (todo.series != null && todo.series!.openId != id)) {
      _fail(AgendaProblem.notFound, id);
    }
    return todo;
  }

  PersonalTodo _settled(PersonalTodo todo, {required bool done}) => todo.copyWith(
        title: todo.seriesTitle ?? todo.title,
        seriesTitle: () => null,
        series: todo.series!.settle(
          now,
          title: todo.title,
          done: done,
          starts: switch (todo.series!.repeat) {
            BeforeEach(:final target) => starts(target),
            _ => const [],
          },
        ),
      );

  void _reopen(String id) {
    final todo = todos[AgendaBook.split(id).$1] ?? _fail(AgendaProblem.notFound, id);
    final series = todo.series;
    if (series == null) {
      if (todo.doneAt == null) _fail(AgendaProblem.notFound, id);
      todos[todo.id] = todo.copyWith(doneAt: () => null);
      return;
    }
    final last = series.history.lastOrNull;
    if (last == null || '${todo.id}/${last.number}' != id) _fail(AgendaProblem.notAllowed, id);
    final after = todo.seriesTitle ?? todo.title;
    todos[todo.id] = todo.copyWith(
      title: last.title,
      seriesTitle: () => last.title == after ? null : after,
      series: series.reopened(),
    );
  }

  void _updateTodo(UpdateTodo change) {
    final id = change.id;
    final todo = _openTodo(id);
    final series = todo.series;
    if (series == null) {
      todos[todo.id] = todo.copyWith(title: change.title, due: change.due, note: change.note);
      return;
    }
    final scope = change.scope ?? _fail(AgendaProblem.scopeNeeded, id);
    final title = change.title;
    todos[todo.id] = todo.copyWith(
      title: title,
      seriesTitle: title == null
          ? null
          : scope == EditScope.one
              ? () => todo.seriesTitle ?? todo.title
              : () => null,
      note: change.note,
      series: switch (change.due) {
        null => null,
        // 跟着日程走的截止由日程定。
        _ when series.repeat is BeforeEach => _fail(AgendaProblem.notAllowed, id),
        final due => series.moved(due()?.date),
      },
    );
  }

  void _remove(String id, EditScope? scope) {
    final (base, _) = AgendaBook.split(id);
    if (todos[base] case final todo?) {
      if (todo.series != null) {
        if (scope == null) _fail(AgendaProblem.scopeNeeded, id);
        if (scope == EditScope.one) {
          todos[base] = _settled(_openTodo(id), done: false);
          return;
        }
      }
      todos.remove(base);
      if (todo.origin?.id case final from?) dismissed.add(from);
      return;
    }
    final event = events[base] ?? _fail(AgendaProblem.notFound, id);
    if (event.single != null || (scope == EditScope.all && id == base)) {
      events.remove(base);
      return;
    }
    final (_, series, original) = _occurrence(id);
    final next = switch (scope) {
      null => _fail(AgendaProblem.scopeNeeded, id),
      EditScope.one => series.withOne(original, const Cancelled()),
      EditScope.following => series.endBefore(original),
      EditScope.all => null,
    };
    if (next == null) {
      events.remove(base);
    } else {
      events[base] = event._with(series: next);
    }
  }
}
