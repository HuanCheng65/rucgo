import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/graduate.dart';
import '../../systems/graduate/grades.dart';
import '../../systems/graduate/timetable.dart';
import '../../systems/portal/service_app.dart';
import '../async_view.dart';
import '../services/capabilities.dart';
import '../services/service_list_page.dart';

/// 「课程与成绩」：成绩按学期排，新的在上；课表、培养方案这些仍走网页，收在底下
/// 一行里。
///
/// 成绩做成原生，是因为研究生系统那一页在手机上没法看：横向撑到 1152 像素，还禁止
/// 缩放。课表已经是单独的标签页，这里不再重复。
class CoursesPage extends ConsumerWidget {
  const CoursesPage({
    super.key,
    required this.capability,
    required this.services,
  });

  final Capability capability;

  /// 门户里手挑的那几条入口。原生没做的从这里走。
  final List<ServiceApp> services;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final grades = ref.watch(gradesProvider);
    final entries = capability.entriesIn(services);

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () => ref
              .refresh(gradesProvider.future)
              .then((_) {}, onError: (Object _) {
            // 失败由下面那一块自己显示出来；下拉的转圈只需要知道结束了。
          }),
          child: ListView(
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              RucPageHeader(title: capability.label(l10n)),
              RucAsync(
                value: grades,
                onRetry: () => ref.invalidate(gradesProvider),
                data: (terms) => terms.isEmpty
                    ? RucMessage(text: l10n.gradesEmpty)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (term, list) in terms)
                            _TermGrades(term: term, grades: list),
                        ],
                      ),
              ),
              if (entries.isNotEmpty) ...[
                const SizedBox(height: Gap.xl),
                RucGroupedItem(
                  first: true,
                  last: true,
                  child: RucListRow(
                    title: l10n.gradesOtherEntries,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ServiceListPage(services: entries),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个学期：学期名与拿到的学分，下面一门一行。
class _TermGrades extends StatelessWidget {
  const _TermGrades({required this.term, required this.grades});

  final Term term;
  final List<Grade> grades;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final earned = grades
        .where((g) => g.passed)
        .fold<double>(0, (sum, g) => sum + g.credits);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.l, pageInset + Gap.xs, Gap.s),
          child: Row(
            children: [
              Expanded(child: Text(term.name, style: t.label)),
              Text(l10n.gradesTermCredits(credits(earned)), style: t.label),
            ],
          ),
        ),
        for (final (i, grade) in grades.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == grades.length - 1,
            child: _GradeRow(grade: grade),
          ),
      ],
    );
  }
}

class _GradeRow extends StatelessWidget {
  const _GradeRow({required this.grade});

  final Grade grade;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l + 2, vertical: Gap.m),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(grade.course, style: t.rowTitle),
                const SizedBox(height: 2),
                Text(
                  l10n.gradesRowMeta(grade.category, credits(grade.credits)),
                  style: t.rowMeta.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: Gap.m),
          // 没及格的用人大红：这一页上唯一要人停下来看的东西。
          Text(grade.score,
              style: t.figureM
                  .copyWith(color: grade.passed ? c.textPrimary : c.brand)),
        ],
      ),
    );
  }
}

/// 学分写成「3」「2.5」，不写「3.0」。
String credits(double value) =>
    value == value.roundToDouble() ? '${value.round()}' : '$value';
