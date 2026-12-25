/// 待处理认哪几种、每种怎么办：识别层登记的待办、日程、交材料，加上邮件才有的「回复」。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agent/tools/format.dart' show hm, ymd;
import '../../design/motion_kit.dart';
import '../../agenda/repeat.dart' show EditScope;
import '../../handin/handin.dart';
import '../../handin/handin_book.dart';
import '../../intake/intake.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_client.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/assistant.dart' show assistantClockProvider;
import '../../state/handin.dart';
import '../../state/mail.dart';
import '../../state/mail_tasks.dart';
import '../../state/mailbox.dart';
import '../agenda/agenda_format.dart';
import '../agenda/intake_kinds.dart' show dueFields, readDue;
import '../handin/handin_page.dart';
import '../intake/intake_actions.dart';
import '../intake/intake_kind.dart';
import '../intake/intake_sheet.dart' show IntakeSource;
import '../intake/kinds.dart';
import 'mail_actions.dart';

const _reply = IntakeSpec(
  id: 'reply',
  describe: '对方在等用户本人回信的事，如确认能不能来、约时间、回答问题。这类都归这里，不归 todo。群发的通知、不需要回信的不算。',
  fields: [
    ...dueFields,
    IntakeField('answers', '用户最可能的几种答复，字符串数组，一到三个，每个八个字以内，如 ["可以参加","想改时间"]。'),
  ],
);

/// 问模型时给出的几种。
final mailTaskSpecs = <IntakeSpec>[for (final k in intakeKinds) k.spec, _reply];

IntakeKind? _kindOf(MailTask task) => intakeKinds.where((k) => k.spec.id == task.found.kind).firstOrNull;

/// 界面上的一件。
class MailTaskView {
  const MailTaskView(this.task, {this.when, this.before, this.start, this.end, required this.urgent});

  final MailTask task;

  /// 截止，或日程的时间。
  final String Function(L10n l10n)? when;

  /// 已经记下的那件原来是什么时候。时间没变、原来没有时间的为 null。
  final String Function(L10n l10n)? before;

  /// 日程的开始与结束，看冲不冲突用。
  final ({DateTime start, DateTime end})? start;

  /// 到什么时候就过了：截止，或日程结束。没写时间的为 null。
  final DateTime? end;

  /// 今天明天就到了。
  final bool urgent;

  bool get replying => task.found.kind == _reply.id;
  bool get event => task.found.kind == 'event';

  /// 用户可能的几种答复。
  List<String> get answers => replying ? task.found.values.texts('answers').take(3).toList() : const [];

  /// 记下以后信里又改了，按钮是把改动更新过去。
  bool get updating => task.changed;

  String action(L10n l10n) => switch (task.found.kind) {
        'handin' when updating => l10n.mailTaskUpdateDue,
        'event' when updating => l10n.mailTaskUpdateEvent,
        _ when updating => l10n.mailTaskUpdateTodo,
        'reply' => l10n.mailReply,
        'handin' => l10n.mailTaskHandin,
        'event' => l10n.mailTaskEvent,
        _ => l10n.mailTaskTodo,
      };
}

/// 还没办、也没过时间的，急的在前。
final mailTaskViewsProvider = Provider<List<MailTaskView>>((ref) {
  final now = ref.watch(assistantClockProvider)();
  return [
    for (final v in ref.watch(openMailTasksProvider))
      if (!(v.end?.isBefore(now) ?? false)) v,
  ];
}, name: 'mailTaskViews');

/// 还没办的，过了时间的也在里面，早的在前。
final openMailTasksProvider = Provider<List<MailTaskView>>((ref) {
  if (ref.watch(mailPrefsProvider.select((p) => p.todo)) != true) return const [];
  final tasks = ref.watch(mailTasksProvider).value?.tasks ?? const <MailTask>[];
  if (tasks.isEmpty) return const [];
  final now = ref.watch(assistantClockProvider)();
  final book = ref.watch(handinBookProvider).value;
  final agenda = ref.watch(agendaBookProvider).value;
  final state = ref.watch(mailboxProvider);
  // 回过的：信上有「已回复」，或发件箱里有接着它的一封。
  final answered = {
    for (final b in state.boxes.values)
      for (final m in b.mails) ...[
        if (m.answered) m.key,
        for (final r in m.references) '${m.account} $r',
      ],
  };
  final out = <(DateTime, MailTaskView)>[];
  for (final task in tasks) {
    if (task.mails.every((m) => state.away.contains(m.key))) continue;
    // 加过的、移出的不再出现，除非加过的那件后来改了时间或地点，而它还在、还没办完。
    final recorded = task.changed ? _recorded(task, agenda, book) : null;
    if (task.done && recorded == null) continue;
    final f = task.found;
    if (f.kind == _reply.id && task.mails.any((m) => answered.contains(m.key) || answered.contains('${m.account} ${m.messageId}'))) {
      continue;
    }
    if (task.saved case final id? when book != null) {
      final Handin? handin = book.handins[id];
      if (handin == null || handin.done) continue;
    }
    DateTime? at, until;
    String Function(L10n l10n)? when;
    ({DateTime start, DateTime end})? span;
    if (f.kind == 'event') {
      final start = f.values.moment('start');
      if (start == null) continue;
      final end = f.values.moment('end');
      span = (
        start: start.at,
        end: end != null && end.at.isAfter(start.at) ? end.at : start.at.add(start.timed ? const Duration(hours: 1) : const Duration(days: 1)),
      );
      until = span.end;
      at = start.at;
      when = (l10n) {
        final day = fullDayText(l10n, start.at, now);
        return start.timed ? l10n.agendaDayTime(day, clockText(start.at)) : day;
      };
    } else if (readDue(f.values, null, IntakeContext(now: task.mail.date)) case final due?) {
      at = until = due.at ?? DateTime(due.date.year, due.date.month, due.date.day + 1);
      when = (l10n) => l10n.mailTaskDue(dueText(l10n, due, now)!);
    }
    final urgent = at != null && at.isBefore(DateTime(now.year, now.month, now.day + 2, 0, 1));
    // 没有时间的排在有时间的后面，新来的在前。
    final before = recorded?.when;
    out.add((
      at ?? DateTime(9000).add(now.difference(task.mail.date)),
      MailTaskView(
        // 更新之前，已经记下的那件照原样办。
        recorded == null && task.changed ? task.copyWith(changed: false) : task,
        when: when,
        before: before == null ? null : (l10n) => before(l10n, now),
        start: span,
        end: until,
        urgent: urgent,
      ),
    ));
  }
  out.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final (_, v) in out) v];
}, name: 'openMailTasks');

/// [task] 加进去的那件现在记的是什么时候。已经办完、删掉、或用户自己改成新的时间了，为 null。
({String Function(L10n l10n, DateTime now)? when})? _recorded(MailTask task, AgendaBook? agenda, HandinBook? handins) {
  final values = task.found.values;
  if (task.saved == null && task.found.kind == 'event') {
    final event = agenda?.eventOf(task.added ?? '')?.single;
    final start = values.moment('start');
    if (event == null || start == null) return null;
    final moved = start.timed && !event.allDay ? event.start != start.at : !DateUtils.isSameDay(event.start, start.at);
    final place = values.text('place');
    if (!moved && (place == null || place == event.place)) return null;
    return (
      when: !moved
          ? null
          : (l10n, now) {
              final day = fullDayText(l10n, event.start, now);
              return event.allDay ? day : l10n.agendaDayTime(day, clockText(event.start));
            },
    );
  }
  final TodoDue? old;
  if (task.saved case final id?) {
    final handin = handins?.handins[id];
    if (handin == null || handin.done) return null;
    old = handin.due;
  } else {
    final todo = agenda?.todoOf(task.added ?? '')?.items().where((t) => !t.done).firstOrNull;
    if (todo == null) return null;
    old = todo.due;
  }
  final due = readDue(values, null, IntakeContext(now: task.mail.date));
  if (due == null || due.deadline == old?.deadline) return null;
  return (when: old == null ? null : (l10n, now) => dueText(l10n, old, now)!);
}

/// 用户已经记下、可能与新来的信说的是同一件的：待办、材料，与往后的日程。
Future<List<MailKnown>> mailKnown(ProviderContainer container) async {
  final now = container.read(assistantClockProvider)();
  final since = now.subtract(const Duration(days: 30));
  final (book, handins) = await (container.read(agendaBookProvider.future), container.read(handinBookProvider.future)).wait;
  String? moment(TodoDue? due) => switch (due) {
        TodoDue(:final day?) => ymd(day),
        TodoDue(:final at?) => '${ymd(at)} ${hm(at)}',
        _ => null,
      };
  MailKnown known(String id, String kind, String title, String? quote, Map<String, Object?> values, {bool handin = false}) =>
      MailKnown(id: id, handin: handin, found: IntakeFound(kind: kind, title: title, quote: quote, values: IntakeValues(values)));
  return [
    for (final h in handins.handins.values)
      if (h.records.lastOrNull?.at.isAfter(since) ?? true)
        known(h.id, 'handin', h.title, h.origin?.quote, {'due': ?moment(h.due)}, handin: true),
    for (final stored in book.todos.values)
      if (stored.items().firstOrNull case final t? when t.doneAt?.isAfter(since) ?? true)
        known(stored.id, 'todo', t.title, t.origin?.quote ?? t.note, {'due': ?moment(t.due)}),
    for (final e in book.events.values)
      if (e.single case final s? when s.end.isAfter(now))
        known(e.id, 'event', s.title, null, {
          'start': s.allDay ? ymd(s.start) : '${ymd(s.start)} ${hm(s.start)}',
          'place': ?s.place,
        }),
  ];
}

/// 日程占着的那段时间已经有的一件。
final mailTaskConflictProvider = Provider.autoDispose.family<String?, ({DateTime start, DateTime end})>((ref, span) {
  final ahead = ref.watch(agendaAheadProvider).value ?? const <AgendaEvent>[];
  return ahead.where((e) => !e.allDay && e.busy && e.start.isBefore(span.end) && e.end.isAfter(span.start)).firstOrNull?.title;
});

/// 按了卡片上的按钮。办完、可以收走时为真。
Future<bool> runMailTask(BuildContext context, MailTaskView view, {MailMessage? message, String? answer}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final task = view.task;
  final tasks = container.read(mailTasksProvider.notifier);
  try {
    if (view.replying) {
      final MailMessage mail = message ?? await container.read(mailDeskProvider).own<MailMessage>(task.mail.account, (a, client) => client.read(a, task.mail));
      if (context.mounted) await replyMail(context, mail, ask: answer == null ? null : l10n.mailChipAnswer(answer));
      return false;
    }
    if (view.updating) return await _update(container, messenger, l10n, view);
    if (task.saved case final id?) {
      await HandinPage.openOn(navigator, id);
      return false;
    }
    final kind = _kindOf(task)!;
    final now = container.read(assistantClockProvider)();
    final ahead = task.found.course == null
        ? const <AgendaEvent>[]
        : await container.read(agendaAheadProvider.future).onError((_, _) => const []);
    final item = IntakeItem(
      title: task.found.title,
      course: task.found.course == null ? null : findCourse(task.found.course!, ahead),
      quote: task.found.quote,
    );
    final origin = IntakeOrigin(kind: 'mail', id: task.mail.key, from: task.mail.from.label);
    final draft = kind.read(item, task.found.values, IntakeContext(now: now, ahead: ahead));
    if (!draft.ready) {
      if (context.mounted) await intake(context, IntakeSource.text(task.found.quote ?? task.found.title, origin: origin));
      return false;
    }
    if (task.found.kind == 'handin') {
      final before = {...(await container.read(handinBookProvider.future)).handins.keys};
      await draft.save(container, item, origin);
      final id = container.read(handinBookProvider).requireValue.handins.keys.firstWhere((k) => !before.contains(k));
      await tasks.change(task.id, (t) => t.copyWith(saved: id));
      await HandinPage.openOn(navigator, id);
      return false;
    }
    final before = await _recordedIds(container);
    final undo = await draft.save(container, item, origin);
    final added = (await _recordedIds(container)).difference(before).firstOrNull;
    await tasks.change(task.id, (t) => t.copyWith(added: () => added));
    messenger.showRucSnackBar(
      view.event ? l10n.mailEventAdded : l10n.mailTodoAdded,
      replace: true,
      action: SnackBarAction(
        label: l10n.mailUndo,
        onPressed: () async {
          try {
            await undo();
            await tasks.change(task.id, (t) => t.copyWith(done: false, added: () => null));
          } on Object catch (error) {
            messenger.showRucSnackBar(l10n.mailChangeFailed(mailErrorText(l10n, error)), replace: true);
          }
        },
      ),
    );
    return true;
  } on Object catch (error) {
    messenger.showRucSnackBar(l10n.mailChangeFailed(mailErrorText(l10n, error)), replace: true);
    return false;
  }
}

Future<Set<String>> _recordedIds(ProviderContainer container) async {
  final book = await container.read(agendaBookProvider.future);
  return {...book.todos.keys, ...book.events.keys};
}

/// 把信里改了的时间、地点更新到已经记下的那件，可以撤销。
Future<bool> _update(ProviderContainer container, ScaffoldMessengerState messenger, L10n l10n, MailTaskView view) async {
  final task = view.task;
  final values = task.found.values;
  final tasks = container.read(mailTasksProvider.notifier);
  final Future<void> Function() undo;
  if (view.event) {
    final start = values.moment('start')!, end = values.moment('end');
    final old = (await container.read(agendaBookProvider.future)).eventOf(task.added!)!.single!;
    // 没说新的结束时间，照原来那么长。
    final from = start.timed || old.allDay ? start.at : start.at.add(Duration(hours: old.start.hour, minutes: old.start.minute));
    final allDay = old.allDay && !start.timed;
    final length = old.allDay == allDay ? old.end.difference(old.start) : const Duration(hours: 1);
    final result = await container.read(agendaChangeProvider)([
      UpdateEvent(
        task.added!,
        start: from,
        end: end != null && end.timed && !allDay && end.at.isAfter(from) ? end.at : from.add(length),
        allDay: allDay,
        place: values.text('place'),
      ),
    ]);
    undo = () => container.read(agendaChangeProvider)(result.undo);
  } else {
    final due = readDue(values, null, IntakeContext(now: task.mail.date));
    if (task.saved case final id?) {
      final book = container.read(handinBookProvider.notifier);
      final old = (await container.read(handinBookProvider.future)).handins[id]!.due;
      await book.change(id, (h) => h.copyWith(due: () => due));
      undo = () => book.change(id, (h) => h.copyWith(due: () => old));
    } else {
      final todo = (await container.read(agendaBookProvider.future)).todoOf(task.added!)!;
      final result = await container.read(agendaChangeProvider)([
        UpdateTodo(
          todo.items().firstWhere((t) => !t.done).id,
          due: () => due,
          scope: todo.series == null ? null : EditScope.one,
        ),
      ]);
      undo = () => container.read(agendaChangeProvider)(result.undo);
    }
  }
  // 材料更新以后卡片还在，等着去提交；另两种由调用的地方收走。
  if (task.saved != null) await tasks.change(task.id, (t) => t.copyWith(changed: false));
  messenger.showRucSnackBar(
    l10n.mailTaskUpdated,
    replace: true,
    action: SnackBarAction(
      label: l10n.mailUndo,
      onPressed: () async {
        try {
          await undo();
          await tasks.change(task.id, (t) => t.copyWith(changed: true));
        } on Object catch (error) {
          messenger.showRucSnackBar(l10n.mailChangeFailed(mailErrorText(l10n, error)), replace: true);
        }
      },
    ),
  );
  return task.saved == null;
}

/// [runMailTask] 说办完了以后，记下来。
Future<void> settleMailTask(MailTasksNotifier tasks, String id) => tasks.change(id, (t) => t.copyWith(done: true, changed: false));

/// 把这一件移出待处理，可以撤销。
void hideMailTask(BuildContext context, MailTask task) {
  final l10n = L10n.of(context);
  final tasks = ProviderScope.containerOf(context, listen: false).read(mailTasksProvider.notifier);
  tasks.change(task.id, (t) => t.copyWith(done: true, changed: false));
  ScaffoldMessenger.of(context).showRucSnackBar(
    l10n.mailTaskHidden,
    replace: true,
    action: SnackBarAction(label: l10n.mailUndo, onPressed: () => tasks.change(task.id, (t) => t.copyWith(done: task.done, changed: task.changed))),
  );
}
