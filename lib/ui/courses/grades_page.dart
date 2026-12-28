import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../plugins/blocks.dart';
import '../../plugins/points.dart';
import '../../state/grade_watch.dart';
import '../../state/graduate.dart';
import '../../state/identity.dart';
import '../../systems/graduate/grades.dart';
import '../../systems/graduate/timetable.dart';
import '../../systems/portal/identity.dart';
import '../../systems/undergraduate/transcript.dart';
import '../async_view.dart';
import 'course_figure.dart';
import 'evaluation_page.dart';

/// 「成绩」：按学期排，新的在上。从服务页「应用」里的「成绩」进来。
///
/// 做成原生，是因为研究生系统那一页在手机上没法看：横向撑到 1152 像素，还禁止
/// 缩放。课表、培养方案这些仍是网页，在服务页「学校服务」的「课程」里。
class GradesPage extends ConsumerStatefulWidget {
  const GradesPage({super.key});

  @override
  ConsumerState<GradesPage> createState() => _GradesPageState();
}

class _GradesPageState extends ConsumerState<GradesPage> {
  @override
  void initState() {
    super.initState();
    // 打开成绩页、成绩到手，就算看过了：「新成绩」磁贴不再提这几门。已经取到的
    // 也要算，所以立即触发一次。
    ref.listenManual(gradeRecordsProvider, (_, records) {
      if (records.hasValue && !records.isLoading) markGradesSeen(ref);
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final account = ref.watch(accountProvider);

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
      body: RucPage(
        title: l10n.gradesTitle,
        onRefresh: () async {
          ref
            ..invalidate(gradesProvider)
            ..invalidate(undergradTranscriptProvider);
          // 只等本人看得到的那一份：另一份归别的培养层次，去取反而报错。
          final Future<Object?>? shown = switch (ref.read(accountProvider).value?.current.level) {
            StudyLevel.graduate => ref.read(gradesProvider.future),
            StudyLevel.undergraduate => ref.read(undergradTranscriptProvider.future),
            _ => null,
          };
          await shown?.then((_) {}, onError: (Object _) {});
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          grades,
        ],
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
          : RucColumnChanges(
              children: [
                for (final (term, list) in terms) _TermGrades(key: ValueKey(term.code), term: term, grades: list),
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
    return RucAsync(
      value: ref.watch(undergradTranscriptProvider),
      onRetry: () => ref.invalidate(undergradTranscriptProvider),
      data: (transcript) => transcript.terms.isEmpty
          ? transcript.withheld > 0
              ? RucMessage(
                  text: l10n.gradesWithheld(transcript.withheld),
                  actionLabel: l10n.gradesGoEvaluate,
                  onAction: () => _evaluate(context),
                )
              : RucMessage(text: l10n.gradesEmpty)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Summary(transcript: transcript),
                // 评完教回来刷新：这一行收起，新出的几门在各自的学期里展开。
                RucMaybe(child: transcript.withheld > 0 ? _Withheld(count: transcript.withheld) : null),
                RucColumnChanges(
                  children: [
                    for (final (i, term) in transcript.terms.indexed)
                      _UndergradTerm(key: _nth(transcript.terms, i, (t) => t.name), term: term),
                  ],
                ),
              ],
            ),
    );
  }
}

/// 按名字认，同名的（重修、同一门课两位老师）按先后分开。
Key _nth<T>(List<T> all, int i, Object Function(T) nameOf) {
  final name = nameOf(all[i]);
  return ValueKey((name, all.take(i).where((x) => nameOf(x) == name).length));
}

Future<void> _evaluate(BuildContext context) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => AppPages.evaluation(const EvaluationPage())));

/// 还有几门课没评教、学校暂不给成绩：一行提示，点了去评教。
class _Withheld extends StatelessWidget {
  const _Withheld({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.only(top: Gap.m),
      child: RucGroupedItem(
        first: true,
        last: true,
        child: InkWell(
          onTap: () => _evaluate(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l + 2, Gap.s + 2, Gap.l, Gap.s + 2),
            child: Row(
              children: [
                Expanded(child: Text(l10n.gradesWithheld(count), style: t.rowTitle)),
                const SizedBox(width: Gap.m),
                Text(l10n.gradesGoEvaluate, style: t.action.copyWith(color: c.brand)),
                Icon(Icons.chevron_right_rounded, size: 20, color: c.brand),
              ],
            ),
          ),
        ),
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
    final c = context.colors.inverse;
    final t = context.type;
    final gpa = transcript.gpa;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.xl),
      decoration: ShapeDecoration(
        color: c.surface,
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
                    style: t.label.copyWith(color: c.textSecondary)),
                const SizedBox(height: Gap.s),
                RucNumberText(gpa == null ? '—' : gpa.toStringAsFixed(2),
                    style: t.figureXL.copyWith(color: c.textPrimary)),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              CourseFigure(credits(transcript.earnedCredits.toDouble()),
                  alignment: Alignment.centerRight, style: t.figureM.copyWith(color: c.textPrimary)),
              Text(l10n.gradesEarned,
                  style: t.rowMeta.copyWith(color: c.textSecondary)),
            ],
          ),
        ],
      ),
    );
  }
}

class _UndergradTerm extends StatelessWidget {
  const _UndergradTerm({super.key, required this.term});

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
                      term.shownGpa ?? '—', credits(term.earnedCredits.toDouble())),
                  style: t.label),
            ],
          ),
        ),
        RucColumnChanges(
          children: [
            for (final (i, course) in term.courses.indexed)
              RucGroupedItem(
                key: _nth(term.courses, i, (c) => c.name),
                first: i == 0,
                last: i == term.courses.length - 1,
                child: PluginWrap.item(
                  point: gradeBlock,
                  rowInset: Gap.l + 2,
                  data: (term: term.name, course: course),
                  builder: (_, item) => _CourseRow(
                    item: item,
                    title: course.name.trim(),
                    meta: l10n.gradesRowMeta(
                        course.category, credits(course.credits.toDouble())),
                    score: course.score,
                    data: (term: term.name, course: course),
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
              ),
          ],
        ),
      ],
    );
  }
}

/// 一个学期：学期名与拿到的学分，下面一门一行。
class _TermGrades extends StatelessWidget {
  const _TermGrades({super.key, required this.term, required this.grades});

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
              pageInset + Gap.xs, Gap.xl, pageInset + Gap.xs, Gap.s),
          child: Row(
            children: [
              Expanded(child: Text(term.name, style: t.label)),
              Text(l10n.gradesTermCredits(credits(earned)), style: t.label),
            ],
          ),
        ),
        RucColumnChanges(
          children: [
            for (final (i, grade) in grades.indexed)
              RucGroupedItem(
                key: _nth(grades, i, (g) => g.course),
                first: i == 0,
                last: i == grades.length - 1,
                child: PluginWrap.item(
                  point: gradeBlock,
                  rowInset: Gap.l + 2,
                  data: (term: term.name, course: grade),
                  builder: (_, item) => _GradeRow(item: item, grade: grade, term: term.name),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _GradeRow extends StatelessWidget {
  const _GradeRow({required this.item, required this.grade, required this.term});

  final PluginItem<GradeProps> item;

  final Grade grade;
  final String term;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return _CourseRow(
      item: item,
      title: grade.course,
      meta: l10n.gradesRowMeta(grade.category, credits(grade.credits)),
      score: grade.score,
      data: (term: term, course: grade),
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
    required this.item,
    required this.title,
    required this.meta,
    required this.score,
    required this.details,
    required this.data,
    this.failed = false,
  });

  final PluginItem<GradeProps> item;
  final String title;
  final String meta;
  final String score;
  final List<(String, String)> details;
  final GradeProps data;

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
    final item = widget.item;
    final details = [
      for (final (label, value) in widget.details)
        if (value.trim().isNotEmpty) (label, value.trim()),
    ];

    final row = InkWell(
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
                      item.withAfterTitle(
                        Text(item.text('course', widget.title), style: item.title(t.rowTitle)),
                      ),
                      const SizedBox(height: 2),
                      Text(widget.meta,
                          style: t.rowMeta.copyWith(color: c.textSecondary)),
                      item.belowInfo(),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.m),
                RucSwitcher(
                  fast: true,
                  alignment: Alignment.centerRight,
                  child: Text(item.text('score', widget.score),
                      key: ValueKey(item.text('score', widget.score)),
                      style: t.figureM.copyWith(
                          color: widget.failed ? c.brand : c.textPrimary)),
                ),
              ],
            ),
            RucExpand(
              open: _open,
              builder: (context) => Padding(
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        RucExpand(open: _open, builder: (_) => PluginSlot(point: gradeDetail, data: widget.data)),
      ],
    );
  }
}

/// 学分写成「3」「2.5」，不写「3.0」。
String credits(double value) =>
    value == value.roundToDouble() ? '${value.round()}' : '$value';
