import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
import 'event_editor.dart';
import 'repeat_sheet.dart';
import 'todos_about.dart';

/// 一条日程的详情：什么时候、在哪儿，下面的待办，以及能对它做什么。
///
/// [more] 是只有调用方知道的几行（课程的周次、代码），排在待办下面。
class EventSheet extends ConsumerWidget {
  const EventSheet({super.key, required this.event, this.more = const [], this.course});

  final AgendaEvent event;
  final List<Widget> more;

  /// 是一节课时交给插件的样子。
  final CourseProps? course;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    EditScope? scope;
    if (event.repeats) {
      scope = await showScopeSheet(context, title: l10n.repeatDeleteTitle, day: event.start);
      if (scope == null) return;
    } else {
      final ok = await showRucConfirm(
        context,
        title: l10n.agendaDelete,
        body: l10n.agendaDeleteBody(event.title),
        confirm: l10n.todoDelete,
        dismiss: l10n.actionCancel,
        destructive: true,
      );
      if (!ok) return;
    }
    if (!context.mounted) return;
    unawaited(changeAgenda(context, ref, [RemoveItem(event.id, scope: scope)], said: l10n.todoDeleted));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    final original = event.original;
    final go = openText(l10n, event.open);
    final series = event.series;
    final book = event.repeats ? ref.watch(agendaBookProvider).value : null;
    final repeat = book == null ? null : eventRepeat(book, event);
    final facts = <(String, String)>[
      (l10n.agendaFieldTime, eventTimeText(l10n, event, now)),
      if (repeat != null)
        (l10n.repeatTitle, repeatText(l10n, repeat.rule, term: ref.watch(agendaTermProvider))),
      if (original != null && original != dateOf(event.start))
        (l10n.agendaFieldOriginal, fullDayText(l10n, original, now)),
      if (event.place case final place?) (l10n.agendaFieldPlace, place),
      for (final d in event.details)
        if (detailLabel(l10n, d.label) case final label?)
          // 调用方给了课程信息，班级在那里写。
          if (d.label != 'class' || more.isEmpty) (label, d.value),
      if (AgendaSource.isApp(event.source)) (l10n.agendaFieldApp, appName(event.source)),
      if (event.change case final change?) (l10n.agendaFieldChangedBy, appName(change.app)),
    ];
    return RucSheetFrame(
      title: event.title,
      children: [
        RucSheetGroup(children: [for (final (label, value) in facts) RucSheetFact(label: label, value: value)]),
        if (course case final course?)
          PluginSlot(point: courseDetail, data: course)
        else
          PluginSlot(point: eventDetail, data: event),
        if (event.kind != EventKind.calendar)
          TodosAbout(
            // 从某一节课来关联的，记成那门课：单独一节课的编号会变。
            link: AgendaLink(
              to: event.kind == EventKind.course && series != null ? series : event.id,
              title: event.title,
            ),
            event: event,
          ),
        if (more.isNotEmpty) RucSheetGroup(children: more),
        if (go != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.m),
            child: RucButton(
              label: go,
              muted: true,
              onPressed: () {
                final navigator = Navigator.of(context);
                navigator.pop();
                unawaited(openAgendaItem(navigator.context, event));
              },
            ),
          ),
        if (event.can.contains(AgendaCan.edit))
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.m),
            child: Row(
              children: [
                Expanded(
                  child: RucButton(label: l10n.todoDelete, muted: true, onPressed: () => _delete(context, ref)),
                ),
                const SizedBox(width: Gap.s),
                Expanded(
                  child: RucButton(
                    label: l10n.agendaEdit,
                    primary: true,
                    onPressed: () {
                      final navigator = Navigator.of(context);
                      navigator.pop();
                      unawaited(EventEditor.edit(navigator.context, event.change?.before as AgendaEvent? ?? event));
                    },
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
