import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/blocks.dart';
import '../../plugins/ui.dart';
import '../../reminders/reminder_plan.dart';
import '../../state/academic.dart';
import '../../state/reminders.dart';
import '../../systems/undergraduate/exams.dart';
import '../agenda/agenda_format.dart' show clockText, weekdayName;
import '../async_view.dart';
import '../format.dart';
import '../settings/reminders_page.dart';

/// 考试安排：本学期各批次（通常就一个「期末考试」）的考试，按时间先后列。
///
/// 网页是一张「场次 × 星期」的大表，手机上横着放不下。这里按日期分组、从早到晚排，
/// 每场一行：几点开考、课程、考场与座位。时间读不出的单独一组放在最后，照写原文。教务处写在批次上的说明（冲突课程何时
/// 补考、几点开考）放在最上面，那是考前最要紧的几句话。
///
/// 研究生的考试不在本科教务里排，研究生身份下这一页多半是空的。
///
/// 顶栏右边的铃铛通往提醒设置，进去后「考试前」那一行会闪一下；考试提醒开着时
/// 铃铛是实心的。
class ExamsPage extends ConsumerWidget {
  const ExamsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final exams = ref.watch(examsProvider);
    final remindersOn = ref.watch(reminderChoicesProvider).on[ReminderKind.exams]!;

    return Scaffold(
      body: RucPage(
        title: l10n.examsTitle,
        actions: [
          RucBarAction(
            icon: remindersOn
                ? Icons.notifications_active_rounded
                : Icons.notifications_none_rounded,
            tooltip: remindersOn ? l10n.examsRemindersOn : l10n.examsRemindersOff,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const RemindersPage(focus: ReminderKind.exams))),
          ),
        ],
        onRefresh: () => ref.refresh(examsProvider.future),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: exams,
            onRetry: () => ref.invalidate(examsProvider),
            data: (batches) => batches.every((b) => b.$2.isEmpty)
                ? RucMessage(text: l10n.examsEmpty)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (batch, list) in batches)
                        if (list.isNotEmpty) _Batch(batch: batch, exams: list),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _Batch extends StatelessWidget {
  const _Batch({required this.batch, required this.exams});

  final ExamBatch batch;
  final List<Exam> exams;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final l10n = L10n.of(context);
    // 接口那边已经从早到晚排好，读不出时间的在最后（键是 null）。
    final days = <DateTime?, List<Exam>>{};
    for (final exam in exams) {
      (days[exam.slot?.day] ??= []).add(exam);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.s, pageInset, Gap.s),
          child: Text(batch.name, style: t.heading),
        ),
        if (batch.note case final note?)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: pageInset),
            padding: const EdgeInsets.all(Gap.l),
            decoration:
                ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
            child: Text(note, style: t.body.copyWith(color: c.textSecondary)),
          ),
        for (final MapEntry(key: day, value: list) in days.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(
                day == null
                    ? l10n.examsUndated
                    : l10n.agendaFullDay(formatDate(l10n, day, now: day), weekdayName(l10n, day.weekday)),
                style: t.label),
          ),
          for (final (i, exam) in list.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == list.length - 1,
              child: PluginWrap.item(
                point: examBlock,
                rowInset: Gap.l,
                data: exam,
                builder: (_, item) => _ExamRow(item: item, exam: exam),
              ),
            ),
        ],
      ],
    );
  }
}

class _ExamRow extends StatelessWidget {
  const _ExamRow({required this.item, required this.exam});

  final PluginItem<Exam> item;

  final Exam exam;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final slot = exam.slot;
    // 左边已经写了几点开考，这里只写它说不清的：读不出的原文、有结束时间的起止、应用改过的。
    final time = item.text('time', exam.time);
    final when = time != exam.time || slot == null ? time : slot.endKnown ? examClockText(slot) : null;
    final where = [
      if (item.text('room', exam.room ?? '') case final room when room.isNotEmpty) room,
      if (exam.seat case final seat?) l10n.examsSeat(seat),
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (slot != null)
            SizedBox(
              width: 58,
              child: Text(clockText(slot.day.add(slot.from)), style: t.figureS),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(child: Text(item.text('course', exam.course), style: item.title(t.rowTitle))),
                    if (exam.conflict) ...[
                      const SizedBox(width: Gap.s),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: Gap.s - 2, vertical: 2),
                        decoration: ShapeDecoration(
                          color: c.warning.withValues(alpha: 0.14),
                          shape: rucShape(Radii.mark),
                        ),
                        child: Text(l10n.examsConflict,
                            style: t.badge.copyWith(color: c.warning)),
                      ),
                    ],
                    ?item.titleEnd(),
                  ],
                ),
                const SizedBox(height: Gap.xs),
                if (when != null) ...[
                  Text(when, style: t.rowMeta),
                  const SizedBox(height: 2),
                ],
                if (where.isNotEmpty) ...[
                  Text(where,
                      style: t.rowMeta.copyWith(color: c.textSecondary)),
                ] else
                  Text(l10n.examsRoomPending,
                      style: t.rowMeta.copyWith(color: c.textTertiary)),
                item.belowInfo(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
