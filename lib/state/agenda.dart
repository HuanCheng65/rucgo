/// 日程与待办的汇总：各来源取来、合并、去掉重复、套上隐藏记录、算好截止。
///
/// **读只从这里读，改只从 [agendaChangeProvider] 改。**页面不各自去拼各个来源，否则去重、
/// 隐藏、截止的算法会有好几份。以后换成插件内核的服务（来源登记、修改结果）也只改这里。
///
/// 某个来源取不到时，别的照常显示，那个来源的情况写在 `sources` 里，由界面说出来。
library;

import 'dart:async';
import 'dart:developer' show log;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../agenda/agenda.dart';
import '../agenda/book.dart';
import '../agenda/repeat.dart';
import '../agenda/school.dart';
import '../calendar/calendar_plan.dart';
import '../l10n/l10n.dart';
import '../plugins/agenda_services.dart';
import '../plugins/builtin/item_plugin.dart';
import '../plugins/kernel.dart';
import '../systems/portal/schedule.dart';
import '../ui/repair/repair_common.dart' show repairFormTitle;
import 'academic.dart';
import 'agenda_book.dart';
import 'app_agenda.dart';
import 'booking.dart';
import 'evaluation.dart';
import 'finance.dart';
import 'handin.dart' show handinTodoSource;
import 'plugins.dart' show pluginKernelProvider, pluginsSettled, serviceRevisionProvider;
import 'obe.dart' show obeTodoSource;
import 'portal.dart';
import 'repair.dart';
import 'settings.dart';

SourceState _stateOf(String source, AsyncValue<Object?> value, {List<String> unreadable = const []}) => SourceState(
      source: source,
      status: value.hasError
          ? SourceStatus.failed
          : value.hasValue
              ? SourceStatus.ready
              : SourceStatus.loading,
      error: value.error,
      unreadable: unreadable,
    );

/// 班级名 → 课程名。
Map<String, String> _names(Ref ref) => {
      for (final MapEntry(:key, :value) in (ref.watch(scheduleCoursesProvider).value ?? const {}).entries)
        key: value.course,
    };

/// 日程里课和自己添加的以外的一个来源：考试、预约。
class EventSource {
  const EventSource({required this.id, required this.read, required this.failed, required this.retry, this.name});

  /// 见 [AgendaSource]。
  final String id;
  final ProviderListenable<({List<AgendaEvent> events, SourceState state})> read;

  /// 叫什么，没登录时列在「登录后可见」里。不给就用 [failed] 那一句。
  final String Function(L10n l10n)? name;

  /// 取不到时说的话与怎么重试。
  final String Function(L10n l10n) failed;
  final void Function(ProviderContainer container) retry;
}

/// 待办、日程的一个来源是一个插件，编号是这个加上来源的名字。
const agendaSourcePrefix = 'agenda.sources.';

String _eventSourceId(EventSource source) => source.id;
String _todoSourceId(TodoSource source) => source.id;

const _sourcePolicy = ServicePolicy(userIntercept: InterceptMode.none);

const eventSources = ListMethod<void, EventSource>('agenda.sources.events@1', id: _eventSourceId, policy: _sourcePolicy);
const todoSources = ListMethod<void, TodoSource>('agenda.sources.todos@1', id: _todoSourceId, policy: _sourcePolicy);

/// 应用能整个代替：代替考试的，用 `provide('agenda.events@1')` 自己列考试。
List<Plugin> agendaSourcePlugins() => [
  ...itemPlugins(agendaSourcePrefix, eventSources, builtinEventSources, open: (_) => true),
  ...itemPlugins(agendaSourcePrefix, todoSources, builtinTodoSources, open: (_) => true),
];

final builtinEventSources = [
  EventSource(
    id: AgendaSource.exams,
    read: _examEventsProvider,
    name: (l10n) => l10n.agendaNameExams,
    failed: (l10n) => l10n.agendaExamsFailed,
    retry: (container) => container.invalidate(examsProvider),
  ),
  EventSource(
    id: AgendaSource.bookings,
    read: _bookingEventsProvider,
    name: (l10n) => l10n.agendaNameBookings,
    failed: (l10n) => l10n.agendaBookingsFailed,
    retry: (container) => container.invalidate(myReservationsProvider),
  ),
];

final _examEventsProvider = Provider.autoDispose<({List<AgendaEvent> events, SourceState state})>((ref) {
  final exams = ref.watch(examsProvider);
  final read = examEvents(exams.value ?? const []);
  return (events: read.events, state: _stateOf(AgendaSource.exams, exams, unreadable: read.unreadable));
}, name: 'agendaExams');

final _bookingEventsProvider = Provider.autoDispose<({List<AgendaEvent> events, SourceState state})>((ref) {
  final bookings = ref.watch(myReservationsProvider);
  return (events: bookingEvents(bookings.value ?? const []), state: _stateOf(AgendaSource.bookings, bookings));
}, name: 'agendaBookings');

final eventSourcesProvider = Provider<List<EventSource>>((ref) {
  ref.watch(serviceRevisionProvider(eventSources));
  return ref.watch(pluginKernelProvider).get(eventSources, null);
}, name: 'eventSources');

/// 这些来源的日程合在一起。
final _bookedProvider = Provider.autoDispose<({List<AgendaEvent> events, List<SourceState> sources})>((ref) {
  final read = [for (final s in ref.watch(eventSourcesProvider)) ref.watch(s.read)];
  return (events: [for (final r in read) ...r.events], sources: [for (final r in read) r.state]);
}, name: 'agendaBooked');

/// 校历上放假的日子，给「放假跳过」的重复日程用。取不到校历时是空的：照常显示，不隐藏。
Set<DateTime> _holidays(Ref ref) {
  final term = ref.watch(storedTermProvider).value;
  final monday = term?.timetable.firstMonday;
  final notes = term?.notes;
  if (term == null || monday == null || notes == null) return const {};
  return readAdjustments(notes, from: monday, to: term.timetable.lastSunday(monday)).holidays;
}

/// 本机存着的那个学期从哪个星期一起、到哪天止，给重复规则的单双周与「学期末」用。
typedef AgendaTerm = ({DateTime firstMonday, DateTime lastDay});

/// 没有课表、或不知道第一周从哪天起时是 null。
final agendaTermProvider = Provider.autoDispose<AgendaTerm?>((ref) {
  final timetable = ref.watch(storedTermProvider).value?.timetable;
  final monday = timetable?.firstMonday;
  return timetable == null || monday == null ? null : (firstMonday: monday, lastDay: dateOf(timetable.lastSunday(monday)));
}, name: 'agendaTerm');

/// [monday] 起那一周门户按周给的课、校历与门户上的个人日程。还没取到、取不到是 null，这时用
/// 课表推出来的（见 [timetableDays]）。
final agendaSchoolWeekProvider = Provider.autoDispose.family<List<AgendaEvent>?, DateTime>((ref, monday) {
  final days = ref.watch(scheduleWeekProvider(monday));
  return days.hasValue ? schoolEvents(days.requireValue, courseNames: _names(ref)) : null;
}, name: 'agendaSchoolWeek');

/// 课以外的日程：考试、预约、自己添加的，过一遍迷你应用。同一段日子只能有这一份输入：应用按
/// 参数记着上一次的结果，两处给的不同就会互相叫对方重算。
final agendaOthersProvider = Provider.autoDispose
    .family<({List<AgendaEvent> events, List<SourceState> sources}), AgendaRange>((ref, range) {
  final booked = ref.watch(_bookedProvider);
  final book = ref.watch(agendaBookProvider);
  final holidays = _holidays(ref);
  bool within(AgendaEvent e) =>
      e.start.isBefore(addDays(range.to, 1)) && (e.end.isAfter(range.from) || e.start == range.from);
  ref.watch(serviceRevisionProvider(agendaEventList));
  final events = ref.read(pluginKernelProvider).get(agendaEventList, (
    range: range,
    events: [
      for (final e in booked.events)
        if (within(e)) e,
      for (final e in book.value?.events.values ?? const <PersonalEvent>[])
        ...e.between(range.from, range.to, holidays: holidays),
    ],
  ));
  return (
    events: [for (final e in events) if (within(e)) e],
    sources: [...booked.sources, _stateOf(AgendaSource.personal, book)],
  );
}, name: 'agendaOthers');

/// 读一次 [agendaOthersProvider]：等本机的读出来、考试和预约取到（或取不到）、应用算完。
/// 本机的读坏了就抛。
Future<({List<AgendaEvent> events, List<SourceState> sources})> readAgendaOthers(
    ProviderContainer container, AgendaRange range) async {
  final provider = agendaOthersProvider(range);
  final ready = Completer<void>();
  final sub = container.listen(provider, fireImmediately: true, (_, now) {
    if (!ready.isCompleted && now.sources.every((s) => s.status != SourceStatus.loading)) ready.complete();
  });
  try {
    await ready.future;
    if (sub.read().sources.firstWhere((s) => s.source == AgendaSource.personal).error case final error?) throw error;
    await _appsDone(container, sub.read, agendaEventJs.settled);
    return sub.read();
  } finally {
    sub.close();
  }
}

/// 等应用装好、各算过一遍。它们的通知在微任务里到，每一步让一下。
Future<void> _appsDone(ProviderContainer container, void Function() read, Future<void> Function() settled) async {
  await pluginsSettled(container.read(pluginKernelProvider));
  await Future<void>.delayed(Duration.zero);
  read();
  await settled();
  await Future<void>.delayed(Duration.zero);
}

/// 读一次 [agendaTodosProvider]：等各来源都取到（或取不到）、应用算完。
Future<AgendaTodos> readAgendaTodos(ProviderContainer container) async {
  final ready = Completer<void>();
  final sub = container.listen(agendaTodosProvider, fireImmediately: true, (_, todos) {
    if (!ready.isCompleted && todos.sources.every((s) => s.status != SourceStatus.loading)) ready.complete();
  });
  try {
    await ready.future;
    // 有跟着课走的截止时，等课取来再读，读到的才是调课以后的。
    if (sub.read().open.any((t) => t.due?.anchor != null)) {
      await container.read(agendaAheadProvider.future).then<void>((_) {}, onError: (_) {});
      sub.read();
    }
    await _appsDone(container, sub.read, agendaTodoJs.settled);
    return sub.read();
  } finally {
    sub.close();
  }
}

/// 从今天到学期末已知的日程，给「下次课前」这类跟着日程走的截止用。
///
/// 今天到下周日用门户日程，调课在那里看得见；再往后用存着的课表与校历推。
final agendaAheadProvider = FutureProvider<List<AgendaEvent>>((ref) async {
  final today = dateOf(DateTime.now());
  final term = await ref.watch(storedTermProvider.future);
  // 日程里只有班级名，课程名要等本机的课表读出来；读不出时用班级名。
  await ref.watch(scheduleCoursesProvider.future).then<void>((_) {}, onError: (_) {});
  final names = _names(ref);
  final booked = ref.watch(_bookedProvider);
  final holidays = _holidays(ref);
  List<ScheduleDay> near;
  try {
    near = (await ref.watch(scheduleOutlookProvider.future)).days;
  } on Object catch (error, stack) {
    // 失败由显示日程的地方说；这里退回课表推出来的。
    log('取不到近两周的日程，截止按课表算', name: 'agenda', error: error, stackTrace: stack);
    near = const [];
  }
  final known = {for (final d in near) d.day};
  final monday = term?.timetable.firstMonday;
  final far = term == null || monday == null
      ? const <ScheduleDay>[]
      : [
          for (final d in timetableDays(
              term.timetable, term.notes ?? const CalendarNotes.empty(), today, term.timetable.lastSunday(monday)))
            if (!known.contains(d.day)) d,
        ];
  // 自己添加的只看眼下存着的，不订阅：完成一件待办不必把课重算一遍。
  final book = await ref.read(agendaBookProvider.future).onError((_, _) => const AgendaBook());
  return [
    ...schoolEvents([...near, ...far], courseNames: names),
    ...booked.events,
    for (final e in book.events.values) ...e.between(today, addDays(today, 90), holidays: holidays),
  ];
}, name: 'agendaAhead');

/// 本机待办之外的一个来源：学校系统，或 App 里别的模块（作业）。
///
/// 加一个来源：在 [builtinTodoSources] 里加一项。待办的编号要以「[id]:」开头，对它的
/// 修改靠这个转回来。
class TodoSource {
  const TodoSource({
    required this.id,
    required this.todos,
    this.stored,
    this.name,
    this.failed,
    this.retry,
    this.refresh,
    this.settle,
    this.moveDues,
  });

  /// 见 [AgendaSource]，与它给出的待办的 `source` 相同。
  final String id;

  /// 全部待办，做完的也在里面。办完就该消失的（评教）直接不给出。
  final ProviderListenable<AsyncValue<List<AgendaTodo>>> todos;

  /// 存在本机的一份，读它不联网；本来就存在本机的与 [todos] 是同一个。截止前的提醒只照它
  /// 排：后台随时读得到，不会因为一次取不到就把排好的撤掉。没有就不提醒。
  final ProviderListenable<AsyncValue<List<AgendaTodo>>>? stored;

  /// 叫什么，没登录时列在「登录后可见」里。不给就用 [failed] 那一句。
  final String Function(L10n l10n)? name;

  /// 取不到时说的话与怎么重试。[failed] 为 null 时不说。
  final String Function(L10n l10n)? failed;
  final void Function(ProviderContainer container)? retry;

  /// 下拉刷新时重取，等有了结果再返回；取不到不抛。没有就不用重取。
  final Future<void> Function(ProviderContainer container)? refresh;

  /// 标为完成（[done] 为 false 是恢复）。能勾选的（`AgendaCan.complete`）必须有它；做不成就抛。
  final Future<void> Function(ProviderContainer container, String todo, {required bool done})? settle;

  /// 跟着课走的截止重算过了，存下来：那一刻过去以后要停在最后算出的时刻。
  final Future<void> Function(ProviderContainer container, Map<String, TodoDue> dues)? moveDues;

  bool owns(String todo) => todo.startsWith('$id:');
}

final todoSourcesProvider = Provider<List<TodoSource>>((ref) {
  ref.watch(serviceRevisionProvider(todoSources));
  return ref.watch(pluginKernelProvider).get(todoSources, null);
}, name: 'todoSources');

final builtinTodoSources = [
  TodoSource(
    id: AgendaSource.evaluation,
    todos: _evaluationTodosProvider,
    name: (l10n) => l10n.agendaNameEvaluation,
    failed: (l10n) => l10n.agendaEvaluationFailed,
    retry: (container) => container.invalidate(evaluationBatchesProvider),
    refresh: (container) {
      container.invalidate(evaluationBatchesProvider);
      container.invalidate(evaluationRoundProvider);
      return _settled(container.read(evaluationReminderProvider.future));
    },
  ),
  TodoSource(
    id: AgendaSource.fees,
    todos: _feeTodosProvider,
    name: (l10n) => l10n.agendaNameFees,
    failed: (l10n) => l10n.agendaFeesFailed,
    retry: (container) => unawaited(container.read(financeProvider.notifier).load()),
    refresh: (container) async {
      if (container.read(financeProvider.exists)) await container.read(financeProvider.notifier).load();
    },
  ),
  TodoSource(
    id: AgendaSource.repair,
    todos: _repairTodosProvider,
    name: (l10n) => l10n.agendaNameRepair,
    failed: (l10n) => l10n.agendaRepairFailed,
    retry: (container) => container.invalidate(repairTicketsProvider),
    refresh: (container) async {
      if (!container.read(repairSubmittedProvider)) return;
      container.invalidate(repairTicketsProvider);
      await _settled(container.read(repairTicketsProvider.future));
    },
  ),
  handinTodoSource,
  obeTodoSource,
];

Future<void> _settled(Future<Object?> f) => f.then<void>((_) {}, onError: (_) {});

final _evaluationTodosProvider = Provider.autoDispose<AsyncValue<List<AgendaTodo>>>((ref) {
  final l10n = ref.watch(_l10nProvider);
  return ref.watch(evaluationReminderProvider).whenData((e) => [
        if (e != null) evaluationTodo(e.batch, e.pending.length, l10n.agendaEvaluation),
      ]);
}, name: 'agendaEvaluation');

final _feeTodosProvider = Provider.autoDispose<AsyncValue<List<AgendaTodo>>>((ref) {
  final l10n = ref.watch(_l10nProvider);
  return ref.watch(owedFeesProvider).whenData((owed) => feeTodos(owed, (y, item) => l10n.agendaFee('$y', item)));
}, name: 'agendaFees');

/// 只对报过修的人去取，与「今天」页一样。
final _repairTodosProvider = Provider.autoDispose<AsyncValue<List<AgendaTodo>>>((ref) {
  if (!ref.watch(repairSubmittedProvider)) return const AsyncData([]);
  final l10n = ref.watch(_l10nProvider);
  return ref
      .watch(repairTicketsProvider)
      .whenData((tickets) => repairTodos(tickets, (kind) => l10n.agendaRepair(repairFormTitle(l10n, kind))));
}, name: 'agendaRepair');

/// 下拉刷新：能联网重取的来源各取一次，等它们都有了结果。
Future<void> refreshTodoSources(ProviderContainer container) => Future.wait([
  for (final s in container.read(todoSourcesProvider)) ?s.refresh?.call(container),
]);

/// 存在本机的日程与待办，读它不联网。提醒、桌面小组件、系统日历用这一份。
class StoredAgenda {
  const StoredAgenda({required this.book, required this.holidays, required this.todos, this.given = const []});

  final AgendaBook book;
  final Set<DateTime> holidays;

  /// 没做完的。跟着课走的截止用上次算好存下的。
  final List<AgendaTodo> todos;

  /// 迷你应用列的日程。
  final List<AgendaEvent> given;

  /// 自己添加的与迷你应用列的日程，从 [from] 到 [to]（含）。
  List<AgendaEvent> events(DateTime from, DateTime to) => [
        for (final e in book.events.values) ...e.between(from, to, holidays: holidays),
        for (final e in given)
          if (e.start.isBefore(addDays(to, 1)) && (e.end.isAfter(from) || e.start == from)) e,
      ];
}

/// 只在 [keepStoredAgenda] 之后跟着本机的改动更新。各处都读完了才有值；日程与待办读坏了是
/// 错误，别的来源读坏了就不含它的。
final storedAgendaProvider = Provider<AsyncValue<StoredAgenda>>((ref) {
  final book = ref.watch(agendaBookProvider);
  final term = ref.watch(storedTermProvider);
  final apps = ref.watch(appAgendaProvider);
  final others = [
    for (final s in ref.watch(todoSourcesProvider))
      if (s.stored case final stored?) ref.watch(stored),
  ];
  bool reading(AsyncValue<Object?> v) => !v.hasValue && !v.hasError;
  if (reading(term) || reading(apps) || others.any(reading)) return const AsyncLoading();
  final holidays = _holidays(ref);
  return book.whenData((book) {
    final moved = [for (final v in others) ...v.value ?? const <AgendaTodo>[]];
    final ids = {for (final t in moved) t.id};
    final given = [...?apps.value?.values];
    return StoredAgenda(book: book, holidays: holidays, given: [for (final a in given) ...a.events], todos: [
      for (final t in moved)
        if (!t.done && !book.hidden.contains(t.id)) t,
      for (final stored in book.todos.values)
        for (final t in stored.items())
          if (!t.done && !ids.contains(t.origin?.sameAs)) t,
      for (final a in given)
        for (final t in a.todos)
          if (!book.hidden.contains(t.id)) t,
    ]);
  });
}, name: 'storedAgenda');

/// 让 [storedAgendaProvider] 一直跟着更新，直到 [container] 销毁。等第一次读完再返回，读坏了
/// 也返回：待办页会说。
Future<void> keepStoredAgenda(ProviderContainer container) async {
  final read = Completer<void>();
  container.listen(storedAgendaProvider, fireImmediately: true, (_, value) {
    if (!value.isLoading && !read.isCompleted) read.complete();
  });
  await read.future;
}

/// 全部待办，与各来源的情况。
class AgendaTodos {
  const AgendaTodos({required this.open, required this.done, required this.sources, this.hidden = const []});

  /// 没做完的，截止早的在前，没有截止的在后，最后是 [AgendaTodo.lapsed]。
  final List<AgendaTodo> open;

  /// 做完的，刚做完的在前。
  final List<AgendaTodo> done;

  /// 用户隐藏了、那边还没办完的。只在待办页最后收着，给人恢复。
  final List<AgendaTodo> hidden;
  final List<SourceState> sources;

  /// 本机存着的已经读出来。
  bool get ready => sources.every((s) => s.source != AgendaSource.personal || s.status == SourceStatus.ready);
}

final agendaTodosProvider = Provider.autoDispose<AgendaTodos>((ref) {
  final book = ref.watch(agendaBookProvider);
  final sources = [for (final s in ref.watch(todoSourcesProvider)) (source: s, value: ref.watch(s.todos))];
  final now = DateTime.now();

  final stored = book.value ?? const AgendaBook();
  // 没有跟着日程走的截止，就不必为它去取考试、预约。
  bool follows(AgendaTodo t) => !t.done && t.due?.anchor != null;
  final ahead = followsEvents(stored) || sources.any((s) => (s.value.value ?? const []).any(follows))
      ? ref.watch(agendaAheadProvider).value
      : null;
  final fresh = ahead == null ? stored : refreshDues(stored, ahead, now);
  if (!identical(fresh, stored)) {
    // 存下来是为了那一刻过去以后停在最后算出的时刻。存不下去不影响这次显示。
    scheduleMicrotask(() {
      if (!ref.mounted) return;
      unawaited(ref
          .read(agendaBookProvider.notifier)
          .refreshDues((book) => refreshDues(book, ahead!, now))
          .onError((error, stack) => log('重算的截止没存下来', name: 'agenda', error: error, stackTrace: stack)));
    });
  }

  final others = <AgendaTodo>[];
  for (final (:source, :value) in sources) {
    final moved = <String, TodoDue>{};
    for (final t in value.value ?? const <AgendaTodo>[]) {
      final due = ahead == null || !follows(t) ? t.due : t.due!.resolved(ahead, now: now);
      if (due?.at != t.due?.at) moved[t.id] = due!;
      others.add(identical(due, t.due) ? t : t.withDue(due));
    }
    if (source.moveDues case final save? when moved.isNotEmpty) {
      final container = ref.container;
      scheduleMicrotask(() {
        if (!ref.mounted) return;
        unawaited(save(container, moved).onError((error, stack) =>
            log('${source.id} 重算的截止没存下来', name: 'agenda', error: error, stackTrace: stack)));
      });
    }
  }
  final otherIds = {for (final t in others) t.id};
  final own = [for (final t in fresh.todos.values) ...t.items()];
  ref.watch(serviceRevisionProvider(agendaTodoList));
  final listed = ref.read(pluginKernelProvider).get(agendaTodoList, [
    for (final t in others)
      if (!t.done && !stored.hidden.contains(t.id)) t,
    for (final t in own)
      // 别的来源里有同一件事时以那边为准。
      if (!t.done && !otherIds.contains(t.origin?.sameAs)) t,
  ]);
  final open = [
    for (final t in listed)
      // 应用列进来的也能隐藏。
      if (!stored.hidden.contains(t.id)) t,
  ];
  // 截止相同的保持添加的次序。
  final order = {for (final (i, t) in open.indexed) t.id: i};
  open.sort((a, b) {
    if (a.lapsed != b.lapsed) return a.lapsed ? 1 : -1;
    final (x, y) = (a.due?.deadline, b.due?.deadline);
    final byDue = x == null || y == null ? (x == null ? 1 : 0) - (y == null ? 1 : 0) : x.compareTo(y);
    return byDue != 0 ? byDue : order[a.id]!.compareTo(order[b.id]!);
  });
  return AgendaTodos(
    open: open,
    done: [for (final t in [...own, ...others]) if (t.done) t]..sort((a, b) => b.doneAt!.compareTo(a.doneAt!)),
    hidden: [
      for (final t in [...others, ...listed])
        if (!t.done && stored.hidden.contains(t.id)) t,
    ],
    sources: [
      for (final (:source, :value) in sources) _stateOf(source.id, value),
      _stateOf(AgendaSource.personal, book),
    ],
  );
}, name: 'agendaTodos');

/// 由数据写成标题的（「完成 3 门课的评教」）用界面的语言。
final _l10nProvider = Provider<L10n>((ref) {
  final wanted = ref.watch(settingsProvider.select((s) => s.locale)) ?? PlatformDispatcher.instance.locale;
  return lookupL10n(L10n.supportedLocales.where((l) => l.languageCode == wanted.languageCode).firstOrNull ??
      L10n.supportedLocales.first);
}, name: 'agendaL10n');

/// 改日程与待办。一组修改全部生效或全部不生效，返回里带着撤销用的 [AgendaResult.undo]。
///
/// 完成与恢复别的来源的待办转给那个来源，见 [TodoSource.settle]；其余的改本机存的。
final agendaChangeProvider = Provider<Future<AgendaResult> Function(List<AgendaChange>)>((ref) => (changes) async {
      final own = <AgendaChange>[];
      final sent = <({TodoSource source, String id, bool done})>[];
      for (final c in changes) {
        final (String, bool)? settled = switch (c) {
          CompleteTodo(:final id) => (id, true),
          ReopenTodo(:final id) => (id, false),
          _ => null,
        };
        final source = settled == null
            ? null
            : ref.read(todoSourcesProvider).where((s) => s.settle != null && s.owns(settled.$1)).firstOrNull;
        source == null ? own.add(c) : sent.add((source: source, id: settled!.$1, done: settled.$2));
      }

      final controller = ref.read(agendaBookProvider.notifier);
      final book = await ref.read(agendaBookProvider.future);
      // 只有「每次课前」这样的重复待办要知道后面的日程，别的修改不等它。
      final needed = book.todos.values.any((t) => t.series?.repeat is BeforeEach) ||
          own.any((c) => c is AddTodo && c.repeat is BeforeEach);
      final ahead = needed ? await ref.read(agendaAheadProvider.future) : const <AgendaEvent>[];
      Future<AgendaResult> change(List<AgendaChange> changes) =>
          controller.change(changes, starts: (to) => startsOf(to, ahead));
      final result = own.isEmpty && sent.isNotEmpty
          ? AgendaResult(book: book, undo: const [], added: const [], dropped: const [])
          : await change(own);

      final settled = <AgendaChange>[];
      try {
        for (final s in sent) {
          await s.source.settle!(ref.container, s.id, done: s.done);
          settled.insert(0, s.done ? ReopenTodo(s.id) : CompleteTodo(s.id));
        }
      } on Object {
        // 前面做成的退回去，免得只生效一半。
        for (final c in settled) {
          final id = c is ReopenTodo ? c.id : (c as CompleteTodo).id;
          await sent.firstWhere((s) => s.id == id).source.settle!(ref.container, id, done: c is CompleteTodo);
        }
        if (result.undo.isNotEmpty) await change(result.undo);
        rethrow;
      }
      return AgendaResult(
        book: result.book,
        undo: [...settled, ...result.undo],
        added: result.added,
        dropped: result.dropped,
      );
    }, name: 'agendaChange');
