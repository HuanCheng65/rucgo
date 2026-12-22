import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import 'agenda_format.dart';

/// 从 [ref] 已知的课里算 [course] 的下一节，写成截止。还不知道下一节时是 null。
TodoDue? nextClassDue(WidgetRef ref, String course) => TodoDue.anchored(
    DueAnchor(to: course, after: DateTime.now()), ref.read(agendaAheadProvider).value ?? const []);

/// 改截止。返回改好的（`due` 为 null 是无截止），关掉不改返回 null。
Future<({TodoDue? due})?> showDueSheet(BuildContext context, {required TodoDue? due, AgendaLink? course}) =>
    showRucSheet<({TodoDue? due})>(context: context, builder: (_) => _DueSheet(due: due, course: course));

class _DueSheet extends ConsumerStatefulWidget {
  const _DueSheet({required this.due, required this.course});

  final TodoDue? due;

  /// 关联的那门课，有它才有「下次课前」。
  final AgendaLink? course;

  @override
  ConsumerState<_DueSheet> createState() => _DueSheetState();
}

class _DueSheetState extends ConsumerState<_DueSheet> {
  late TodoDue? _due = widget.due;

  bool get _byClass => _due?.anchor != null;

  void _pickDay(DateTime day) {
    // 原来定过钟点的保留；从「下次课前」改来的不带那节课的时刻。
    final at = _byClass ? null : _due?.at;
    setState(() => _due = at == null
        ? TodoDue.day(dateOf(day))
        : TodoDue.at(DateTime(day.year, day.month, day.day, at.hour, at.minute)));
  }

  Future<void> _pickTime() async {
    final l10n = L10n.of(context);
    final at = _byClass ? null : _due?.at;
    final picked = await showRucTimePicker(
      context,
      initialTime: at == null ? const TimeOfDay(hour: 18, minute: 0) : TimeOfDay.fromDateTime(at),
      confirm: l10n.actionDone,
      dismiss: l10n.actionCancel,
    );
    if (picked == null || !mounted) return;
    final day = _due?.date ?? dateOf(DateTime.now());
    setState(() => _due = TodoDue.at(DateTime(day.year, day.month, day.day, picked.hour, picked.minute)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    final today = dateOf(now);
    final course = widget.course;
    ref.watch(agendaAheadProvider);
    final next = course == null ? null : nextClassDue(ref, course.to);
    final at = _byClass ? null : _due?.at;
    final day = _due?.date;
    final first = day != null && day.isBefore(today) ? day : today;

    return RucSheetFrame(
      title: l10n.todoDue,
      action: Row(
        children: [
          Expanded(
            child: RucButton(
              label: l10n.todoNoDue,
              muted: true,
              onPressed: () => Navigator.of(context).pop((due: null)),
            ),
          ),
          const SizedBox(width: Gap.s),
          Expanded(
            child: RucButton(
              label: l10n.actionDone,
              primary: true,
              onPressed: () => Navigator.of(context).pop((due: _due)),
            ),
          ),
        ],
      ),
      children: [
        if (next != null)
          RucSheetGroup(children: [
            RucSheetOption(
              label: l10n.todoNextClass,
              value: dueText(l10n, next, now, short: true),
              selected: _byClass,
              onTap: () => setState(() => _due = next),
            ),
          ]),
        CalendarDatePicker(
          // 选中的由外面定：选了「下次课前」，日历跟着落到那一天。
          key: ValueKey((day, _byClass)),
          initialDate: day,
          currentDate: today,
          firstDate: first,
          lastDate: DateTime(today.year + 2, today.month, today.day),
          onDateChanged: _pickDay,
        ),
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.todoDueTime,
            value: at == null ? l10n.todoDueAnyTime : clockText(at),
            chevron: at == null,
            trailing: at == null
                ? null
                : IconButton(
                    icon: Icon(Icons.close_rounded, size: 20, color: context.colors.textTertiary),
                    tooltip: l10n.todoDueAnyTime,
                    onPressed: () => setState(() => _due = TodoDue.day(dateOf(at))),
                  ),
            onTap: _pickTime,
          ),
        ]),
      ],
    );
  }
}
