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
import '../async_view.dart';
import '../settings/reminders_page.dart';

/// 考试安排：本学期各批次（通常就一个「期末考试」）的考试，按时间先后列。
///
/// 网页是一张「场次 × 星期」的大表，手机上横着放不下。这里按场次分组、组内按
/// 星期排，每场一行：课程、时间、考场与座位。教务处写在批次上的说明（冲突课程何时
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
    // 按场次分组，场次的先后就是接口给的先后。
    final sessions = <String, List<Exam>>{};
    for (final exam in exams) {
      (sessions[exam.session] ??= []).add(exam);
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
        for (final MapEntry(key: session, value: list) in sessions.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(session, style: t.label),
          ),
          for (final (i, exam) in list.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == list.length - 1,
              child: PluginWrap.item(
                point: examBlock,
                slots: examSlots,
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
    final where = [
      if (item.text('room', exam.room ?? '') case final room when room.isNotEmpty) room,
      if (exam.seat case final seat?) l10n.examsSeat(seat),
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Text(_weekday(l10n, exam.weekday),
                style: t.rowMeta.copyWith(color: c.textSecondary)),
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
                    ?item.titleEnd(context),
                  ],
                ),
                const SizedBox(height: Gap.xs),
                Text(item.text('time', exam.time), style: t.rowMeta),
                if (where.isNotEmpty) ...[
                  const SizedBox(height: 2),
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

  static String _weekday(L10n l10n, int weekday) => [
        l10n.weekdayMon,
        l10n.weekdayTue,
        l10n.weekdayWed,
        l10n.weekdayThu,
        l10n.weekdayFri,
        l10n.weekdaySat,
        l10n.weekdaySun,
      ][weekday - 1];
}
