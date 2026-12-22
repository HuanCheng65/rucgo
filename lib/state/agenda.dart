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

import '../agenda/agenda.dart';
import '../agenda/book.dart';
import '../agenda/repeat.dart';
import '../agenda/school.dart';
import '../calendar/calendar_plan.dart';
import '../l10n/l10n.dart';
import '../systems/portal/schedule.dart';
import 'academic.dart';
import 'agenda_book.dart';
import 'booking.dart';
import 'evaluation.dart';
import 'portal.dart';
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

/// 考试与预约，换成日程。
final _bookedProvider = Provider.autoDispose<({List<AgendaEvent> events, List<SourceState> sources})>((ref) {
  final exams = ref.watch(examsProvider);
  final bookings = ref.watch(myReservationsProvider);
  final read = examEvents(exams.value ?? const []);
  return (
    events: [...read.events, ...bookingEvents(bookings.value ?? const [])],
    sources: [
      _stateOf(AgendaSource.exams, exams, unreadable: read.unreadable),
      _stateOf(AgendaSource.bookings, bookings),
    ],
  );
}, name: 'agendaBooked');

/// 校历上放假的日子，给「放假跳过」的重复日程用。取不到校历时是空的：照常显示，不隐藏。
Set<DateTime> _holidays(Ref ref) {
  final term = ref.watch(storedTermProvider).value;
  final monday = term?.timetable.firstMonday;
  final notes = term?.notes;
  if (term == null || monday == null || notes == null) return const {};
  return readAdjustments(notes, from: monday, to: term.timetable.lastSunday(monday)).holidays;
}

/// 一周的日程。
class AgendaWeek {
  const AgendaWeek({required this.school, required this.others, required this.sources});

  /// 门户按周给的课、校历与门户上的个人日程。还没取到、取不到是 null，这时用课表推出来的
  /// （见 [timetableDays]）。
  final List<AgendaEvent>? school;

  /// 考试、预约与自己添加的。
  final List<AgendaEvent> others;
  final List<SourceState> sources;
}

/// [monday] 起那一周的日程。
final agendaWeekProvider = Provider.autoDispose.family<AgendaWeek, DateTime>((ref, monday) {
  final sunday = addDays(monday, 6);
  final days = ref.watch(scheduleWeekProvider(monday));
  final booked = ref.watch(_bookedProvider);
  final book = ref.watch(agendaBookProvider);
  final holidays = _holidays(ref);
  return AgendaWeek(
    school: days.hasValue ? schoolEvents(days.requireValue, courseNames: _names(ref)) : null,
    others: [
      for (final e in booked.events)
        if (e.start.isBefore(addDays(sunday, 1)) && e.end.isAfter(monday)) e,
      for (final e in book.value?.events.values ?? const <PersonalEvent>[])
        ...e.between(monday, sunday, holidays: holidays),
    ],
    sources: [
      _stateOf(AgendaSource.courses, days),
      ...booked.sources,
      _stateOf(AgendaSource.personal, book),
    ],
  );
}, name: 'agendaWeek');

/// 自己添加的日程，从 [from] 到 [to]（含）。
final agendaOwnEventsProvider =
    FutureProvider.autoDispose.family<List<AgendaEvent>, ({DateTime from, DateTime to})>((ref, range) async {
  final holidays = _holidays(ref);
  final book = await ref.watch(agendaBookProvider.future);
  return [for (final e in book.events.values) ...e.between(range.from, range.to, holidays: holidays)];
}, name: 'agendaOwnEvents');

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

/// 全部待办，与各来源的情况。
class AgendaTodos {
  const AgendaTodos({required this.open, required this.done, required this.sources});

  /// 没做完的，截止早的在前，没有截止的在后。
  final List<AgendaTodo> open;

  /// 做完的，刚做完的在前。
  final List<AgendaTodo> done;
  final List<SourceState> sources;

  /// 本机存着的已经读出来。
  bool get ready => sources.every((s) => s.source != AgendaSource.personal || s.status == SourceStatus.ready);
}

final agendaTodosProvider = Provider.autoDispose<AgendaTodos>((ref) {
  final book = ref.watch(agendaBookProvider);
  final evaluation = ref.watch(evaluationReminderProvider);
  final l10n = ref.watch(_l10nProvider);
  final now = DateTime.now();

  final stored = book.value ?? const AgendaBook();
  // 没有跟着日程走的截止，就不必为它去取考试、预约。
  final ahead = followsEvents(stored) ? ref.watch(agendaAheadProvider).value : null;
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

  final school = [
    if (evaluation.value case final e?) evaluationTodo(e.batch, e.pending.length, l10n.agendaEvaluation),
  ];
  final schoolIds = {for (final t in school) t.id};
  final own = [for (final t in fresh.todos.values) ...t.items()];
  final open = [
    for (final t in school)
      if (!stored.hidden.contains(t.id)) t,
    for (final t in own)
      // 学校系统里有同一件事时以那边为准。
      if (!t.done && !schoolIds.contains(t.origin?.sameAs)) t,
  ];
  // 截止相同的保持添加的次序。
  final order = {for (final (i, t) in open.indexed) t.id: i};
  open.sort((a, b) {
    final (x, y) = (a.due?.deadline, b.due?.deadline);
    final byDue = x == null || y == null ? (x == null ? 1 : 0) - (y == null ? 1 : 0) : x.compareTo(y);
    return byDue != 0 ? byDue : order[a.id]!.compareTo(order[b.id]!);
  });
  return AgendaTodos(
    open: open,
    done: [for (final t in own) if (t.done) t]..sort((a, b) => b.doneAt!.compareTo(a.doneAt!)),
    sources: [_stateOf(AgendaSource.evaluation, evaluation), _stateOf(AgendaSource.personal, book)],
  );
}, name: 'agendaTodos');

/// 由数据写成标题的（「完成 3 门课的评教」）用界面的语言。
final _l10nProvider = Provider<L10n>((ref) {
  final wanted = ref.watch(settingsProvider.select((s) => s.locale)) ?? PlatformDispatcher.instance.locale;
  return lookupL10n(L10n.supportedLocales.where((l) => l.languageCode == wanted.languageCode).firstOrNull ??
      L10n.supportedLocales.first);
}, name: 'agendaL10n');

/// 改日程与待办。一组修改全部生效或全部不生效，返回里带着撤销用的 [AgendaResult.undo]。
final agendaChangeProvider = Provider<Future<AgendaResult> Function(List<AgendaChange>)>((ref) => (changes) async {
      final book = ref.read(agendaBookProvider.notifier);
      // 只有「每次课前」这样的重复待办要知道后面的日程，别的修改不等它。
      final needed = (await ref.read(agendaBookProvider.future)).todos.values.any((t) => t.series?.repeat is BeforeEach) ||
          changes.any((c) => c is AddTodo && c.repeat is BeforeEach);
      final ahead = needed ? await ref.read(agendaAheadProvider.future) : const <AgendaEvent>[];
      return book.change(changes, starts: (to) => startsOf(to, ahead));
    }, name: 'agendaChange');
