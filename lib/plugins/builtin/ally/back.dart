/// 隔久了再打开 Remi Ally：停在新的一屏，Remi 说一句接下来的课、考试或作业。
///
/// 这句话照规则写，不经过模型：打开就有。取的是「今天」页和待办页的同一份数据，没取到的不说。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agenda/agenda.dart';
import '../../../agenda/school.dart';
import '../../../l10n/l10n.dart';
import '../../../state/agenda.dart';
import '../../../state/assistant.dart';
import '../../../state/portal.dart';
import 'settings.dart';

/// Remi 说的那句 [text]，与输入框上方的两条建议 [asks]。课表没取到时 [text] 为空。
typedef AllyBack = ({String? text, List<String> asks});

final allyBackProvider = Provider.autoDispose.family<AllyBack, L10n>((ref, l10n) {
  final now = ref.watch(assistantClockProvider)();
  final today = _day(now), last = _later(today, 6);
  final outlook = ref.watch(scheduleOutlookProvider);
  final names = ref.watch(scheduleCoursesProvider).value ?? const {};
  final exams = ref.watch(agendaOthersProvider((from: today, to: last)));
  final todos = ref.watch(agendaTodosProvider);
  final days = outlook.value?.days ?? const [];
  bool has(DateTime day) => days.any((d) => d.day == day);
  return allyBack(
    l10n,
    now: now,
    // 几天前取的那份盖不住接下来一周，不照它说「没有课」。
    events: has(today) && has(last)
        ? [
            ...schoolEvents(days, courseNames: {for (final MapEntry(:key, :value) in names.entries) key: value.course}),
            for (final e in exams.events)
              if (e.source == AgendaSource.exams) e,
          ]
        : null,
    homework: [for (final t in todos.open) if (_homework.contains(t.source)) t],
    homeworkKnown: todos.sources.every((s) => !_homework.contains(s.source) || s.status == SourceStatus.ready),
  );
}, name: 'allyBack');

const _homework = {AgendaSource.obe, AgendaSource.handin};

DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);
DateTime _later(DateTime day, int days) => DateTime(day.year, day.month, day.day + days);

/// [events] 是今天起的课与考试，没取到是 null；[homework] 是没交的作业，[homeworkKnown] 是各处都取到了。
///
/// 先说今天还有的课；没有了，说今明两天截止的作业、明天的课、一周内截止的作业、再往后的课；都没有就直说。
AllyBack allyBack(
  L10n l10n, {
  required DateTime now,
  required List<AgendaEvent>? events,
  required List<AgendaTodo> homework,
  required bool homeworkKnown,
}) {
  final today = _day(now);
  String day(DateTime d) => switch (_day(d).difference(today).inHours) {
        < 12 => '',
        < 36 => l10n.allyBackTomorrow,
        _ when _day(d).isAfter(_later(today, 7 - today.weekday)) => l10n.allyBackNextWeekday(d),
        _ => l10n.allyBackWeekday(d),
      };
  String when(DateTime at) => '${day(at)}${l10n.allyBackTime(at)}';

  AllyBack say(List<String> lines, {String? ask}) =>
      (text: lines.isEmpty ? null : lines.join('\n'), asks: [ask ?? l10n.allyAskTomorrow, l10n.allyAskNote]);

  String next(AgendaEvent e) => switch ((e.source == AgendaSource.exams, e.place)) {
        (true, final place?) => l10n.allyBackExamAt(when(e.start), e.title, place),
        (true, _) => l10n.allyBackExam(when(e.start), e.title),
        (_, final place?) => l10n.allyBackClassAt(when(e.start), e.title, place),
        _ => l10n.allyBackClass(when(e.start), e.title),
      };

  final due = [
    for (final t in homework)
      if (t.due case final d? when d.deadline.isAfter(now) && d.date.isBefore(_later(today, 7))) t,
  ]..sort((a, b) => a.due!.deadline.compareTo(b.due!.deadline));
  String deadline(AgendaTodo t) {
    final at = t.due!.at, date = t.due!.date;
    final text = at != null
        ? '${day(at).isEmpty ? l10n.allyBackToday : day(at)}${l10n.allyBackTime(at)} '
        : (day(date).isEmpty ? l10n.allyBackToday : day(date)).trim();
    return switch (t.about.firstOrNull) {
      final course? => l10n.allyBackHomeworkDue(course.title, text),
      null => l10n.allyBackDue(t.title, text),
    };
  }

  if (events == null) return say([if (due.firstOrNull case final t?) deadline(t)]);

  final lessons = [
    for (final e in events)
      if (!e.allDay && (e.source == AgendaSource.courses || e.source == AgendaSource.exams)) e,
  ]..sort((a, b) => a.start.compareTo(b.start));
  final ahead = [for (final e in lessons) if (e.start.isAfter(now)) e];
  final nextOne = ahead.firstOrNull;
  if (nextOne != null && _day(nextOne.start) == today) {
    return say([next(nextOne)], ask: switch (nextOne.place) { final p? => l10n.allyAskRoute(p), null => null });
  }
  final now0 = lessons.where((e) => !e.start.isAfter(now) && e.end.isAfter(now)).firstOrNull;
  final head = now0 != null
      ? l10n.allyBackOngoing(now0.title, l10n.allyBackTime(now0.end))
      : lessons.any((e) => _day(e.start) == today)
          ? l10n.allyBackDone
          : l10n.allyBackNoneToday;
  final tomorrow = _later(today, 1);
  if (due.firstOrNull case final t? when !t.due!.date.isAfter(tomorrow)) return say([head, deadline(t)]);
  if (nextOne != null && _day(nextOne.start) == tomorrow) return say([head, next(nextOne)]);
  if (due.firstOrNull case final t?) return say([head, deadline(t)]);
  if (nextOne != null) return say([head, next(nextOne)]);
  if (now0 != null) return say([head]);
  return say([homeworkKnown ? l10n.allyBackFree : l10n.allyBackNoClass], ask: l10n.allyAskActivities);
}

/// 上次看着对话是什么时候：之后发来的简报与变化提醒是没看过的。
final allyLookedProvider = Provider((ref) => AllyLooked(ref), name: 'allyLooked');

class AllyLooked {
  AllyLooked(this._ref);

  static const _file = 'looked';

  final Ref _ref;
  DateTime? _last;
  Future<void>? _loading;

  /// 用 [missed] 以前先读出来。
  Future<void> load() => _loading ??= () async {
    final saved = await _ref.read(allyDataProvider).files.read(_file);
    _last ??= saved == null ? null : DateTime.parse(saved);
  }();

  Future<void> mark() {
    final now = _last = _ref.read(assistantClockProvider)();
    return _ref.read(allyDataProvider).files.write(_file, now.toIso8601String());
  }

  /// [source] 在 [at] 发来的一条，是不是还没看过的简报或变化提醒。
  bool missed(String? source, DateTime at) {
    if (source != briefingSource && source != changesSource && source != childSource) return false;
    return _last == null || at.isAfter(_last!);
  }
}
