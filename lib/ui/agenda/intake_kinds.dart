/// 待办与日程怎么从原文里认出来，见 `ui/intake/intake_kind.dart`。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../design/components.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../intake/intake.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_plan.dart';
import '../../state/agenda.dart';
import '../intake/intake_kind.dart';
import 'agenda_format.dart';
import 'due_sheet.dart';
import 'event_when.dart';

/// 有截止的几种都用这两个字段，读法见 [readDue]。
const dueFields = [
  IntakeField('due', '截止。原文说了哪天的写 YYYY-MM-DD，说了钟点的写 YYYY-MM-DD HH:MM，没说写 null。'),
  IntakeField('next_class', '原文说的是「下次上课前」「下节课交」时写 true，这时 due 写 null；别的写 false。'),
];

/// [dueFields] 读成截止。说的是下次课前又不知道是哪门课时没有截止。
TodoDue? readDue(IntakeValues values, AgendaLink? course, IntakeContext context) {
  if (values.flag('next_class')) {
    return course == null
        ? null
        : TodoDue.anchored(DueAnchor(to: course.to, after: context.now), context.ahead);
  }
  return switch (values.moment('due')) {
    null => null,
    (:final at, timed: true) => TodoDue.at(at),
    (:final at, timed: false) => TodoDue.day(at),
  };
}

/// 换了课程以后的截止：跟着课走的改跟新的那门，别的不变。
TodoDue? dueOnCourse(TodoDue? due, AgendaLink? course, IntakeContext context) => due?.anchor == null
    ? due
    : course == null
        ? null
        : TodoDue.anchored(DueAnchor(to: course.to, after: context.now), context.ahead);

/// 编辑面板里「截止」那一行。
class DueOption extends StatelessWidget {
  const DueOption({super.key, required this.due, required this.course, required this.onChanged});

  final TodoDue? due;
  final AgendaLink? course;
  final ValueChanged<TodoDue?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucSheetOption(
      label: l10n.todoDue,
      value: dueText(l10n, due, DateTime.now()) ?? l10n.todoDueNone,
      chevron: true,
      onTap: () async {
        FocusManager.instance.primaryFocus?.unfocus();
        final picked = await showDueSheet(context, due: due, course: course);
        if (picked != null) onChanged(picked.due);
      },
    );
  }
}

/// 存进本机的日程与待办。
Future<IntakeUndo> _change(ProviderContainer container, AgendaChange change) async {
  final apply = container.read(agendaChangeProvider);
  final result = await apply([change]);
  return () => apply(result.undo);
}

class TodoIntake extends IntakeKind {
  const TodoIntake();

  @override
  IntakeSpec get spec => const IntakeSpec(
        id: 'todo',
        describe: '要用户去做、有做完的时候的事，如填问卷、网上报名、缴费、在平台交作业、回复。',
        fields: dueFields,
      );

  @override
  String label(L10n l10n) => l10n.todosTitle;

  @override
  ReminderTarget get view => const OpenTodos();

  @override
  IntakeDraft read(IntakeItem item, IntakeValues values, IntakeContext context) =>
      _TodoDraft(readDue(values, item.course, context));
}

class _TodoDraft extends IntakeDraft {
  const _TodoDraft(this.due);

  final TodoDue? due;

  @override
  String? summary(L10n l10n, DateTime now) => dueText(l10n, due, now);

  @override
  List<Widget> rows(BuildContext context, IntakeItem item, ValueChanged<IntakeDraft> onChanged) =>
      [DueOption(due: due, course: item.course, onChanged: (due) => onChanged(_TodoDraft(due)))];

  @override
  IntakeDraft onCourse(IntakeItem item, IntakeContext context) => _TodoDraft(dueOnCourse(due, item.course, context));

  @override
  Future<IntakeUndo> save(ProviderContainer container, IntakeItem item, IntakeOrigin origin) => _change(
        container,
        AddTodo(
          item.title,
          due: due,
          about: [?item.course],
          origin: TodoOrigin(kind: origin.kind, id: origin.id, from: origin.from, quote: item.quote),
          by: 'remi',
          again: true,
        ),
      );
}

class EventIntake extends IntakeKind {
  const EventIntake();

  @override
  IntakeSpec get spec => const IntakeSpec(
        id: 'event',
        describe: '到了某个时间要到场、参加的事，如讲座、班会、组会、面试、活动。只是截止时间的不算。',
        fields: [
          IntakeField('start', '开始。YYYY-MM-DD HH:MM，只说了哪天的写 YYYY-MM-DD。'),
          IntakeField('end', '结束，写法同 start，没说写 null。'),
          IntakeField('place', '地点，照抄。'),
        ],
      );

  @override
  String label(L10n l10n) => l10n.intakeKindEvent;

  @override
  ReminderTarget get view => const OpenTimetable();

  @override
  IntakeDraft read(IntakeItem item, IntakeValues values, IntakeContext context) {
    final start = values.moment('start');
    if (start == null) return _EventDraft(when: null, place: values.text('place') ?? '');
    final end = values.moment('end');
    // 只说了开始的按一小时算；结束写得比开始早的当没说。
    final last = end != null && end.timed == start.timed && !end.at.isBefore(start.at) ? end.at : null;
    return _EventDraft(
      when: start.timed
          ? EventWhen(
              start: start.at,
              end: last == null || last == start.at ? start.at.add(const Duration(hours: 1)) : last,
            )
          : EventWhen(
              start: start.at.add(const Duration(hours: 9)),
              end: (last ?? start.at).add(const Duration(hours: 10)),
              allDay: true,
            ),
      place: values.text('place') ?? '',
    );
  }
}

class _EventDraft extends IntakeDraft {
  const _EventDraft({required this.when, required this.place});

  /// 原文没说时间的为 null，要用户补上。
  final EventWhen? when;
  final String place;

  @override
  bool get ready => when?.ordered ?? false;

  SingleEvent _event(String title, EventWhen when) => SingleEvent(
        title: title,
        place: place.trim().isEmpty ? null : place.trim(),
        start: when.storedStart,
        end: when.storedEnd,
        allDay: when.allDay,
      );

  @override
  String? summary(L10n l10n, DateTime now) {
    final when = this.when;
    if (when == null) return l10n.intakeNoTime;
    if (!when.ordered) return l10n.agendaEndBeforeStart;
    return eventTimeText(
      l10n,
      AgendaEvent(
        id: '',
        title: '',
        source: AgendaSource.personal,
        kind: EventKind.other,
        start: when.storedStart,
        end: when.storedEnd,
        allDay: when.allDay,
      ),
      now,
    );
  }

  @override
  List<Widget> rows(BuildContext context, IntakeItem item, ValueChanged<IntakeDraft> onChanged) {
    final l10n = L10n.of(context);
    void set(EventWhen when) => onChanged(_EventDraft(when: when, place: place));
    return [
      if (when case final at?)
        ...eventWhenRows(context, at, set)
      else
        RucSheetOption(
          label: l10n.agendaFieldTime,
          value: l10n.intakeNoTime,
          chevron: true,
          onTap: () async {
            final now = DateTime.now();
            final day = await pickEventDay(context, DateTime(now.year, now.month, now.day, 9));
            if (day != null) set(EventWhen(start: day, end: day.add(const Duration(hours: 1))));
          },
        ),
      _PlaceField(place: place, onChanged: (text) => onChanged(_EventDraft(when: when, place: text))),
    ];
  }

  @override
  Future<IntakeUndo> save(ProviderContainer container, IntakeItem item, IntakeOrigin origin) =>
      _change(container, AddEvent(_event(item.title, when!), about: [?item.course], by: 'remi'));
}

class _PlaceField extends StatefulWidget {
  const _PlaceField({required this.place, required this.onChanged});

  final String place;
  final ValueChanged<String> onChanged;

  @override
  State<_PlaceField> createState() => _PlaceFieldState();
}

class _PlaceFieldState extends State<_PlaceField> {
  late final _text = TextEditingController(text: widget.place);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RucTextField.inline(
        controller: _text,
        hint: L10n.of(context).agendaFieldPlace,
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.l - 2),
        onChanged: widget.onChanged,
      );
}
