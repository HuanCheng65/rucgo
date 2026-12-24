import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/graduate/timetable.dart' show Term;
import '../agenda/agenda_format.dart';
import 'schedule_plan.dart';

/// 点标题出来的面板：换学期、整个学期哪几天忙、去本学期课程。
class TermSheet extends StatelessWidget {
  const TermSheet({
    super.key,
    required this.plan,
    required this.now,
    required this.week,
    required this.terms,
    required this.term,
    required this.courses,
    required this.updated,
    required this.onWeek,
    required this.onTerm,
    required this.onCourses,
    required this.onRefresh,
  });

  final SchedulePlan plan;
  final DateTime now;

  /// 正看着第几周。
  final int week;
  final List<Term> terms;
  final Term term;

  /// 这学期几门课。
  final int courses;

  /// 课表是什么时候更新的，点了再更新一次。
  final String updated;
  final void Function(int week) onWeek;
  final void Function(Term) onTerm;
  final VoidCallback onCourses;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    void then(VoidCallback run) {
      Navigator.of(context).pop();
      run();
    }

    return RucSheetFrame(
      children: [
        RucSheetGroup(
          children: [
            RucSheetOption(
              label: term.name,
              chevron: terms.length > 1,
              onTap: terms.length > 1 ? () => _pickTerm(context) : null,
            ),
          ],
        ),
        if (plan.teachingWeeks > 0)
          RucSheetGroup(
            children: [_Heat(plan: plan, now: now, week: week, onWeek: (w) => then(() => onWeek(w)))],
          ),
        RucSheetGroup(
          children: [
            RucSheetOption(
              label: l10n.timetableCourses,
              value: l10n.scheduleCourseCount(courses),
              chevron: true,
              onTap: () => then(onCourses),
            ),
            RucSheetOption(
              label: updated,
              trailing: Icon(Icons.refresh_rounded, size: 20, color: context.colors.textTertiary),
              onTap: () => then(onRefresh),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _pickTerm(BuildContext context) async {
    final sheet = Navigator.of(context);
    final picked = await showRucSheet<Term>(
      context: context,
      builder: (context) => RucSheetFrame(
        title: L10n.of(context).timetableTerm,
        children: [
          RucSheetGroup(
            children: [
              for (final t in terms)
                RucSheetOption(
                  label: t.name,
                  selected: t.code == term.code,
                  onTap: () => Navigator.of(context).pop(t),
                ),
            ],
          ),
        ],
      ),
    );
    if (picked == null || !sheet.mounted) return;
    sheet.pop();
    if (picked.code != term.code) onTerm(picked);
  }
}

/// 一周一行、一天一格，越深那天排得越满，有考试的全黑。
class _Heat extends StatelessWidget {
  const _Heat({required this.plan, required this.now, required this.week, required this.onWeek});

  final SchedulePlan plan;
  final DateTime now;
  final int week;
  final void Function(int week) onWeek;

  static const _cell = 24.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final thisWeek = plan.dated ? plan.weekOf(dateOf(now)) : null;
    final label = MediaQuery.textScalerOf(context).scale(13) + 20;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.m, Gap.m),
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(width: label + Gap.s),
              for (var d = 1; d <= 7; d++)
                Expanded(
                  child: Text(weekdayName(l10n, d),
                      textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: t.cellMeta),
                ),
            ],
          ),
          const SizedBox(height: Gap.xs),
          for (var w = 1; w <= plan.teachingWeeks; w++)
            Semantics(
              button: true,
              label: plan.weekName(l10n, w),
              excludeSemantics: true,
              onTap: () => onWeek(w),
              child: InkWell(
                onTap: () => onWeek(w),
                customBorder: rucShape(Radii.inner),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1.5),
                  child: Row(
                    children: [
                      Container(
                        width: label,
                        height: _cell,
                        alignment: Alignment.center,
                        margin: const EdgeInsets.only(right: Gap.s),
                        decoration: ShapeDecoration(
                          color: w == thisWeek ? c.textPrimary : null,
                          shape: RoundedSuperellipseBorder(
                            borderRadius: BorderRadius.circular(Radii.inner),
                            side: w == week && w != thisWeek ? BorderSide(color: c.textPrimary, width: 1.5) : BorderSide.none,
                          ),
                        ),
                        child: Text(
                          '$w',
                          style: t.figureS.copyWith(
                            fontSize: 13,
                            color: w == thisWeek
                                ? c.background
                                : thisWeek != null && w < thisWeek
                                ? c.textTertiary
                                : c.textPrimary,
                          ),
                        ),
                      ),
                      for (var d = 0; d < 7; d++) Expanded(child: _day(c, addDays(plan.mondayOfWeek(w), d))),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _day(RucColors c, DateTime day) {
    final events = plan.timedOn(day);
    final minutes = events.fold(0, (sum, e) => sum + minuteOn(day, e.end) - minuteOn(day, e.start));
    final exam = events.any((e) => e.kind == EventKind.exam);
    final today = plan.dated && day == dateOf(now);
    return Container(
      height: _cell,
      margin: const EdgeInsets.symmetric(horizontal: 1.5),
      decoration: ShapeDecoration(
        color: Color.alphaBlend(
          c.textPrimary.withValues(alpha: exam ? 1 : (minutes / 60 * 0.085).clamp(0, 0.5)),
          c.background,
        ),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.mark + 1),
          side: today ? BorderSide(color: c.brand, width: 2, strokeAlign: BorderSide.strokeAlignOutside) : BorderSide.none,
        ),
      ),
    );
  }
}
