/// 任务以后什么时候办：下次的一行字，与点开后的「时间与要求」。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/tasks/task.dart';
import '../../agent/tasks/task_brief.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/tasks.dart';
import '../background_notice.dart';
import '../booking/room_timeline.dart' show clockText;
import 'action_cards.dart' show taskRows, wakesText;

/// 「明天 08:00 再次查询」。
String upcomingText(L10n l10n, TaskBrief brief) {
  final TaskBrief(:task, :last) = brief;
  final next = brief.next!;
  return l10n.taskNext(
    switch (next.at) {
      final at? => dayTime(l10n, at),
      // 等新记录的、课表还没取到的。
      null => wakesText(l10n, [for (final w in task.wakes) if (w is EventWake || w is ClassWake) w]),
    },
    next.reason ??
        (task.isReminder
            ? l10n.taskNextRemind
            : last == null
            ? l10n.taskNextStart
            : task.acts == TaskActs.notify
            ? l10n.taskNextLook
            : l10n.taskNextAct),
  );
}

/// 「今天 08:00」「明天 08:00」「12月28日 08:00」。
String dayTime(L10n l10n, DateTime at) {
  final time = clockText(Duration(hours: at.hour, minutes: at.minute));
  final today = DateUtils.dateOnly(DateTime.now());
  return switch (DateTime.utc(at.year, at.month, at.day).difference(DateTime.utc(today.year, today.month, today.day)).inDays) {
    0 => l10n.todayReservationToday(time),
    1 => l10n.todayReservationTomorrow(time),
    _ => '${l10n.taskDay(at)} $time',
  };
}

/// 「时间与要求」。按了「修改」为真：改任务是对 Remi 说一句，由页面把输入框打开。
Future<bool> showTaskPlan(BuildContext context, WidgetRef ref, AgentTask task) async {
  final edit = await showRucSheet<bool>(context: context, builder: (_) => _Plan(task));
  if (edit != false || !context.mounted) return edit ?? false;
  if (await confirmTaskCancel(context, task) && context.mounted) await cancelTask(ref, task.id);
  return false;
}

/// 取消任务前的确认，任务卡与「时间与要求」共用。
Future<bool> confirmTaskCancel(BuildContext context, AgentTask task) {
  final l10n = L10n.of(context);
  return showRucConfirm(
    context,
    title: l10n.taskDelete,
    body: task.isReminder
        ? l10n.taskCancelRemind
        : task.acts == TaskActs.notify
        ? l10n.taskCancelLook
        : l10n.taskCancelAct,
    confirm: l10n.taskDelete,
    dismiss: l10n.taskKeep,
    destructive: true,
  );
}

class _Plan extends StatelessWidget {
  const _Plan(this.task);

  final AgentTask task;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final note = t.rowMeta.copyWith(color: c.textSecondary);
    return RucSheetFrame(
      title: l10n.taskPlanTitle,
      action: Row(
        spacing: Gap.s,
        children: [
          Expanded(
            child: RucButton(
              label: l10n.taskDelete,
              muted: true,
              danger: true,
              onPressed: () => Navigator.of(context).pop(false),
            ),
          ),
          Expanded(
            child: RucButton(label: l10n.taskEdit, primary: true, onPressed: () => Navigator.of(context).pop(true)),
          ),
        ],
      ),
      children: [
        RucSheetGroup(
          children: [
            for (final r in taskRows(l10n, task))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m + 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(r.label, style: note),
                    Text(r.value, style: t.body.copyWith(color: c.textPrimary)),
                    if (r.note case final n? when n.isNotEmpty) Text(n, style: note),
                  ],
                ),
              ),
          ],
        ),
        if (task.exact) const BackgroundNotice(padding: EdgeInsets.only(bottom: Gap.m)),
      ],
    );
  }
}
