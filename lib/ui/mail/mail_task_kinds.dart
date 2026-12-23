/// 待处理认哪几种、每种怎么办：识别层登记的待办、日程、交材料，加上邮件才有的「回复」。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../design/motion_kit.dart';
import '../../handin/handin.dart';
import '../../intake/intake.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_client.dart';
import '../../state/agenda.dart';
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
  const MailTaskView(this.task, {this.when, this.start, required this.urgent});

  final MailTask task;

  /// 截止，或日程的时间。
  final String Function(L10n l10n)? when;

  /// 日程的开始与结束，看冲不冲突用。
  final ({DateTime start, DateTime end})? start;

  /// 今天明天就到了。
  final bool urgent;

  bool get replying => task.found.kind == _reply.id;
  bool get event => task.found.kind == 'event';

  /// 用户可能的几种答复。
  List<String> get answers => replying ? task.found.values.texts('answers').take(3).toList() : const [];

  String action(L10n l10n) => switch (task.found.kind) {
        'reply' => l10n.mailReply,
        'handin' => l10n.mailTaskHandin,
        'event' => l10n.mailTaskEvent,
        _ => l10n.mailTaskTodo,
      };
}

/// 还没办的，急的在前。
final mailTaskViewsProvider = Provider<List<MailTaskView>>((ref) {
  if (ref.watch(mailPrefsProvider.select((p) => p.todo)) != true) return const [];
  final tasks = ref.watch(mailTasksProvider).value?.tasks ?? const <MailTask>[];
  if (tasks.isEmpty) return const [];
  final now = ref.watch(assistantClockProvider)();
  final book = ref.watch(handinBookProvider).value;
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
    if (task.done || state.away.contains(task.mail.key)) continue;
    final f = task.found;
    if (f.kind == _reply.id && (answered.contains(task.mail.key) || answered.contains('${task.mail.account} ${task.mail.messageId}'))) {
      continue;
    }
    if (task.saved case final id? when book != null) {
      final Handin? handin = book.handins[id];
      if (handin == null || handin.done) continue;
    }
    DateTime? at;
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
      if (span.end.isBefore(now)) continue;
      at = start.at;
      when = (l10n) {
        final day = fullDayText(l10n, start.at, now);
        return start.timed ? l10n.agendaDayTime(day, clockText(start.at)) : day;
      };
    } else if (readDue(f.values, null, IntakeContext(now: task.mail.date)) case final due?) {
      final end = due.at ?? DateTime(due.date.year, due.date.month, due.date.day + 1);
      if (end.isBefore(now)) continue;
      at = end;
      when = (l10n) => l10n.mailTaskDue(dueText(l10n, due, now)!);
    }
    final urgent = at != null && at.isBefore(DateTime(now.year, now.month, now.day + 2, 0, 1));
    // 没有时间的排在有时间的后面，新来的在前。
    out.add((at ?? DateTime(9000).add(now.difference(task.mail.date)), MailTaskView(task, when: when, start: span, urgent: urgent)));
  }
  out.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final (_, v) in out) v];
}, name: 'mailTaskViews');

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
    final undo = await draft.save(container, item, origin);
    messenger.showRucSnackBar(
      view.event ? l10n.mailEventAdded : l10n.mailTodoAdded,
      replace: true,
      action: SnackBarAction(
        label: l10n.mailUndo,
        onPressed: () async {
          try {
            await undo();
            await tasks.change(task.id, (t) => t.copyWith(done: false));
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

/// 把这一件移出待处理，可以撤销。
void hideMailTask(BuildContext context, MailTask task) {
  final l10n = L10n.of(context);
  final tasks = ProviderScope.containerOf(context, listen: false).read(mailTasksProvider.notifier);
  tasks.change(task.id, (t) => t.copyWith(done: true));
  ScaffoldMessenger.of(context).showRucSnackBar(
    l10n.mailTaskHidden,
    replace: true,
    action: SnackBarAction(label: l10n.mailUndo, onPressed: () => tasks.change(task.id, (t) => t.copyWith(done: false))),
  );
}
