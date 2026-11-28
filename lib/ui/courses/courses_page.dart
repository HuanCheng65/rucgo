import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/graduate.dart';
import '../../state/identity.dart';
import '../../systems/graduate/grades.dart';
import '../../systems/graduate/timetable.dart';
import '../../systems/portal/identity.dart';
import '../../systems/portal/service_app.dart';
import '../../systems/undergraduate/transcript.dart';
import '../async_view.dart';
import '../services/capabilities.dart';
import '../services/service_list_page.dart';
import '../web_page.dart';
import 'free_rooms_page.dart';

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
    final account = ref.watch(accountProvider);
    final entries = capability.entriesIn(services);

    // 成绩去哪查由当前身份的培养层次决定：本科在本科教务，研究生在研究生系统。
    // 层次跟着身份存在本机，见 [Account]。
    final Widget grades = !account.showsValue
        ? RucAsync(
            value: account,
            onRetry: () => ref.invalidate(accountProvider),
            data: (_) => const SizedBox.shrink(),
          )
        : switch (account.requireValue.current.level) {
            StudyLevel.graduate => const _GraduateGrades(),
            StudyLevel.undergraduate => const _UndergradGrades(),
            StudyLevel.other || null => RucMessage(
                text: l10n.gradesLevelUnknown(
                    account.requireValue.current.levelText ?? '')),
          };

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            ref
              ..invalidate(gradesProvider)
              ..invalidate(undergradTranscriptProvider);
          },
          child: ListView(
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              RucPageHeader(title: capability.label(l10n)),
              // 空闲教室不分身份、不看成绩，放在最上面一行，一点就到。
              RucGroupedItem(
                first: true,
                last: true,
                child: RucListRow(
                  title: l10n.freeRoomsTitle,
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const FreeRoomsPage())),
                ),
              ),
              const SizedBox(height: Gap.l),
              grades,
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

/// 研究生成绩：研究生系统「我的成绩」，按学期排。
class _GraduateGrades extends ConsumerWidget {
  const _GraduateGrades();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return RucAsync(
      value: ref.watch(gradesProvider),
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
    );
  }
}

/// 本科成绩：顶上一块写全部学期的平均学分绩点与已取得学分，下面按学期排。
class _UndergradGrades extends ConsumerWidget {
  const _UndergradGrades();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final transcript = ref.watch(undergradTranscriptProvider);
    if (transcript.error is EvaluationRequired && !transcript.isLoading) {
      return RucMessage(
        text: l10n.gradesEvaluationRequired,
        actionLabel: l10n.gradesOpenJw,
        onAction: () => openInApp(
            context, Uri.parse('https://jw.ruc.edu.cn/'), l10n.gradesOpenJw),
      );
    }
    return RucAsync(
      value: transcript,
      onRetry: () => ref.invalidate(undergradTranscriptProvider),
      data: (transcript) => transcript.terms.isEmpty
          ? RucMessage(text: l10n.gradesEmpty)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Summary(transcript: transcript),
                for (final term in transcript.terms) _UndergradTerm(term: term),
              ],
            ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.transcript});

  final UndergradTranscript transcript;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final gpa = transcript.gpa;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.xl + 2),
      decoration: ShapeDecoration(
        color: c.textPrimary,
        shape: rucShape(Radii.card),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.gradesGpa,
                    style: t.label.copyWith(color: c.surface.withValues(alpha: 0.7))),
                const SizedBox(height: Gap.s),
                Text(gpa == null ? '—' : gpa.toStringAsFixed(2),
                    style: t.figureXL.copyWith(color: c.surface)),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(credits(transcript.earnedCredits.toDouble()),
                  style: t.figureM.copyWith(color: c.surface)),
              Text(l10n.gradesEarned,
                  style: t.rowMeta.copyWith(color: c.surface.withValues(alpha: 0.7))),
            ],
          ),
        ],
      ),
    );
  }
}

class _UndergradTerm extends StatelessWidget {
  const _UndergradTerm({required this.term});

  final UndergradTerm term;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.xl, pageInset + Gap.xs, Gap.s),
          child: Row(
            children: [
              Expanded(child: Text(term.name, style: t.label)),
              Text(
                  l10n.gradesTermSummary(
                      term.gpa, credits(term.earnedCredits.toDouble())),
                  style: t.label),
            ],
          ),
        ),
        for (final (i, course) in term.courses.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == term.courses.length - 1,
            child: _CourseRow(
              title: course.name.trim(),
              meta: l10n.gradesRowMeta(
                  course.category, credits(course.credits.toDouble())),
              score: course.score,
              details: [
                (l10n.gradeTeacher, course.teacher),
                (l10n.gradeDepartment, course.department),
                (l10n.gradeNature, course.nature),
                (l10n.gradeExam, course.exam),
                ...course.components,
                (l10n.gradePoint, course.gradePoint?.toString() ?? ''),
                (l10n.gradeFlag, course.flag),
              ],
            ),
          ),
      ],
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
    return _CourseRow(
      title: grade.course,
      meta: l10n.gradesRowMeta(grade.category, credits(grade.credits)),
      score: grade.score,
      failed: !grade.passed,
      details: [
        (l10n.gradeTeacher, grade.teacher),
        (l10n.gradeScale, grade.scale),
        (l10n.gradeExam, grade.attempt),
        (l10n.gradePercent, grade.percent?.toString() ?? ''),
        (l10n.gradePoint, grade.gradePoint?.toString() ?? ''),
      ],
    );
  }
}

/// 一门课一行：课名、类别与学分、成绩。点一下在原地展开这门课的其余信息，再点
/// 收起。没有值的项不列，一项都没有就点不开。
class _CourseRow extends StatefulWidget {
  const _CourseRow({
    required this.title,
    required this.meta,
    required this.score,
    required this.details,
    this.failed = false,
  });

  final String title;
  final String meta;
  final String score;
  final List<(String, String)> details;

  /// 没及格：成绩用人大红，这一页上唯一要人停下来看的东西。
  final bool failed;

  @override
  State<_CourseRow> createState() => _CourseRowState();
}

class _CourseRowState extends State<_CourseRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final details = [
      for (final (label, value) in widget.details)
        if (value.trim().isNotEmpty) (label, value.trim()),
    ];

    return InkWell(
      onTap: details.isEmpty ? null : () => setState(() => _open = !_open),
      child: Padding(
        padding:
            const EdgeInsets.symmetric(horizontal: Gap.l + 2, vertical: Gap.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.title, style: t.rowTitle),
                      const SizedBox(height: 2),
                      Text(widget.meta,
                          style: t.rowMeta.copyWith(color: c.textSecondary)),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.m),
                Text(widget.score,
                    style: t.figureM.copyWith(
                        color: widget.failed ? c.brand : c.textPrimary)),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: !_open
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.only(top: Gap.m),
                      child: Column(
                        children: [
                          for (final (label, value) in details)
                            Padding(
                              padding: const EdgeInsets.only(top: Gap.xs),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(label,
                                        style: t.rowMeta
                                            .copyWith(color: c.textSecondary)),
                                  ),
                                  Text(value, style: t.rowMeta),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 学分写成「3」「2.5」，不写「3.0」。
String credits(double value) =>
    value == value.roundToDouble() ? '${value.round()}' : '$value';
