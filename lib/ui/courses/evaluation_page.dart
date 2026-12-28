import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../state/evaluation.dart';
import '../../state/graduate.dart';
import '../../systems/evaluation.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import '../failure.dart';
import '../format.dart';
import 'evaluation_form_page.dart';

/// 「评教」：期末的学生教学评价，本科与研究生同一页。从成绩页的提示、「今天」页的评教磁贴、服务页
/// 「学习」里进来。
///
/// 主角是还有几门没提交、哪天截止。下面按状态分三组：已保存待提交的（默认全勾上，底部
/// 一键提交）、还没评的、已提交的。规则照网页：每门先保存（可反复改），再在列表里
/// 勾选提交，提交后不能改。
class EvaluationPage extends ConsumerStatefulWidget {
  const EvaluationPage({super.key});

  @override
  ConsumerState<EvaluationPage> createState() => _EvaluationPageState();
}

class _EvaluationPageState extends ConsumerState<EvaluationPage> {
  /// 用户点选的批次；没点过就看 [defaultBatch]。
  EvaluationBatch? _picked;

  /// 取消了勾选的课，按 id。存好的多半都要交，默认全勾上；提交前还有一次确认。
  final _skipped = <String>{};

  bool _submitting = false;
  bool _savingAll = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final batches = ref.watch(evaluationBatchesProvider);
    final now = DateTime.now();
    final batch = switch (batches) {
      AsyncValue(:final value?) => _picked != null && value.contains(_picked) ? _picked : defaultBatch(value, now),
      _ => null,
    };
    final round = batch == null ? null : ref.watch(evaluationRoundProvider(batch));
    final editable = batch != null &&
        batch.byIndicator &&
        batch.isOpen(now) &&
        round?.value?.forbidden == false;
    final submittable = editable ? round!.requireValue.submittable : const <EvaluationCourse>[];
    final selected = [for (final c in submittable) if (!_skipped.contains('${c.id}')) c];

    return Scaffold(
      body: RucPage(
        title: l10n.evaluationTitle,
        onRefresh: () async {
          ref.invalidate(evaluationBatchesProvider);
          if (batch != null) {
            ref.invalidate(evaluationRoundProvider(batch));
            await ref.read(evaluationRoundProvider(batch).future).then((_) {}, onError: (Object _) {});
          }
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        bottomBar: submittable.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
                child: RucButton(
                  label: selected.isEmpty
                      ? l10n.evaluationSubmitNone
                      : l10n.evaluationSubmitCount(selected.length),
                  primary: true,
                  busy: _submitting,
                  onPressed: selected.isEmpty || _savingAll ? null : () => _submit(batch!, selected),
                ),
              ),
        children: [
          RucAsync(
            value: batches,
            onRetry: () => ref.invalidate(evaluationBatchesProvider),
            data: (list) => batch == null
                ? RucMessage(text: l10n.evaluationNoBatch)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (list.length > 1) _BatchPicker(batches: list, current: batch, onPick: _pick),
                      // 换了批次是另一份清单：整块交替，不让上一批的课一门门收走。
                      RucSwitcher(
                        child: RucAsync(
                          key: ValueKey(batch),
                          value: round!,
                          onRetry: () => ref.invalidate(evaluationRoundProvider(batch)),
                          data: (round) => _round(context, round, now, editable, named: list.length == 1),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  void _pick(EvaluationBatch batch) {
    HapticFeedback.selectionClick();
    setState(() {
      _picked = batch;
      _skipped.clear();
    });
  }

  /// [named]：只有一个批次、上面没有批次可选时，主角块里写上批次名。
  Widget _round(BuildContext context, EvaluationRound round, DateTime now, bool editable, {required bool named}) {
    final l10n = L10n.of(context);
    final batch = round.batch;
    if (!batch.byIndicator) {
      return RucMessage(
        text: l10n.evaluationUseWeb,
        actionLabel: l10n.evaluationOpenJw,
        onAction: () => openInApp(context, Uri.parse('https://jw.ruc.edu.cn/'), l10n.evaluationOpenJw, refresh: [evaluationBatchesProvider, evaluationRoundProvider]),
      );
    }
    final status = round.forbidden
        ? l10n.evaluationForbidden
        : batch.notStarted(now)
            ? l10n.evaluationStartsOn(formatDate(l10n, batch.start, now: now))
            : !batch.isOpen(now)
                ? l10n.evaluationEnded(formatDate(l10n, batch.lastDay, now: now))
                : null;
    final submittable = round.submittable;
    final unsaved = round.unsaved;
    final submitted = [for (final c in round.courses) if (c.submitted) c];
    final allSelected = !submittable.any((c) => _skipped.contains('${c.id}'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Summary(round: round, now: now, status: status, named: named),
        if (!round.forbidden && round.courses.isEmpty) RucMessage(text: l10n.evaluationEmpty),
        // 保存、提交以后课从一组挪到另一组：原来那里收起，新的那里展开；一组空了整组收起。
        RucMaybe(
          child: editable && unsaved.isNotEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                  child: RucButton(
                    label: l10n.evaluationSaveAll(unsaved.length),
                    icon: Icons.thumb_up_alt_outlined,
                    busy: _savingAll,
                    onPressed: _submitting ? null : () => _saveAll(batch, unsaved),
                  ),
                )
              : null,
        ),
        RucMaybe(
          child: submittable.isEmpty
              ? null
              : _Section(
                  label: l10n.evaluationSectionSaved,
                  action: editable
                      ? RucSwitcher(
                          fast: true,
                          alignment: Alignment.centerRight,
                          child: RucTextButton(
                            key: ValueKey(allSelected),
                            label: allSelected ? l10n.evaluationSelectNone : l10n.evaluationSelectAll,
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              setState(() => allSelected
                                  ? _skipped.addAll([for (final c in submittable) '${c.id}'])
                                  : _skipped.clear());
                            },
                          ),
                        )
                      : null,
                  courses: submittable,
                  selected: editable
                      ? {for (final c in submittable) if (!_skipped.contains('${c.id}')) '${c.id}'}
                      : null,
                  onToggle: (c) {
                    HapticFeedback.selectionClick();
                    setState(() => _skipped.contains('${c.id}') ? _skipped.remove('${c.id}') : _skipped.add('${c.id}'));
                  },
                  onOpen: (c) => _open(batch, c, editable),
                ),
        ),
        RucMaybe(
          child: unsaved.isEmpty
              ? null
              : _Section(
                  label: l10n.evaluationSectionUnsaved,
                  courses: unsaved,
                  onOpen: (c) => _open(batch, c, editable),
                ),
        ),
        RucMaybe(
          child: submitted.isEmpty
              ? null
              : _Section(
                  label: l10n.evaluationSectionSubmitted,
                  courses: submitted,
                  onOpen: (c) => _open(batch, c, false),
                ),
        ),
      ],
    );
  }

  Future<void> _open(EvaluationBatch batch, EvaluationCourse course, bool editable) async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => EvaluationFormPage(batch: batch, course: course, editable: editable && !course.submitted),
    ));
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showRucSnackBar(L10n.of(context).evaluationSavedOne(course.name), replace: true);
    }
  }

  /// [already]：登录过期之前已经存好的门数。给了就是刚登录回来接着存的，再说要登录就
  /// 不再重来。
  Future<void> _saveAll(EvaluationBatch batch, List<EvaluationCourse> courses, {int? already}) async {
    final l10n = L10n.of(context);
    setState(() => _savingAll = true);
    final result = await AsyncValue.guard(() => saveAllWithDefaults(ref, batch, courses));
    if (!mounted) return;
    setState(() => _savingAll = false);
    switch (result) {
      case AsyncData(value: final done):
        final saved = done.saved.length + (already ?? 0);
        if (done.skipped.isNotEmpty || done.empty.isNotEmpty) {
          await showRucNotice(
            context,
            title: saved == 0 ? l10n.evaluationNoneSaved : l10n.evaluationSavedCount(saved),
            body: [
              if (done.skipped.isNotEmpty) l10n.evaluationSkipped(_names(done.skipped)),
              if (done.empty.isNotEmpty) l10n.evaluationNoQuestionnaireCourses(_names(done.empty)),
            ].join('\n'),
            close: l10n.actionGotIt,
          );
        } else {
          ScaffoldMessenger.of(context).showRucSnackBar(l10n.evaluationSavedCount(saved), replace: true);
        }
      case AsyncError(error: SessionExpired(:final system)):
        if (!await signIn(context, ref, system) || !mounted || already != null) return;
        // 清单重取一遍，只接着存剩下的。取不到时列表那里会写明，不在这里再说一次。
        final round = await AsyncValue.guard(() => ref.read(evaluationRoundProvider(batch).future));
        if (!mounted) return;
        if (round.value case EvaluationRound(:final unsaved) when unsaved.isNotEmpty) {
          await _saveAll(batch, unsaved, already: courses.length - unsaved.length);
        }
      case AsyncError(:final error):
        await showRucNotice(
          context,
          title: l10n.evaluationSaveFailedTitle,
          body: errorReason(l10n, error),
          close: l10n.actionGotIt,
        );
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  /// 「数据库系统概论（卢卫）」：同名的课（如一门课两位老师）靠老师分开。
  static String _names(List<EvaluationCourse> courses) => [
        for (final c in courses)
          courses.where((o) => o.name == c.name).length > 1 && c.teacher.isNotEmpty ? '${c.name}（${c.teacher}）' : c.name,
      ].join('、');

  /// 照网页：先问是否在网上操作的时间范围内，再确认，再提交。
  ///
  /// 途中登录过期，登录回来接着做，只重来一次（[again]）；确认过的不再问（[_send]）。
  Future<void> _submit(EvaluationBatch batch, List<EvaluationCourse> courses, {bool again = false}) async {
    final l10n = L10n.of(context);
    final repo = ref.read(evaluationSourceProvider(batch.system));
    setState(() => _submitting = true);
    final open = await AsyncValue.guard(() => repo.evaluationWindowOpen(batch));
    if (!mounted) return;
    setState(() => _submitting = false);
    if (open case AsyncError(:final error)) {
      return _failed(l10n, error, resume: again ? null : () => _submit(batch, courses, again: true));
    }
    if (open.value != true) {
      await showRucNotice(context, title: l10n.evaluationOutOfWindow, close: l10n.actionGotIt);
      return;
    }
    // 存过之后又改了、没再保存的：提交的是存着的那份，交了就改不了，要先说。
    final drafts = ref.read(evaluationDraftsProvider);
    final edited = [for (final c in courses) if (drafts.containsKey(EvaluationDrafts.key(batch, c))) c];
    final ok = await showRucConfirm(
      context,
      title: l10n.evaluationSubmitTitle,
      body: [
        l10n.evaluationSubmitBody(courses.length),
        if (edited.isNotEmpty) l10n.evaluationSubmitUnsaved(_names(edited)),
      ].join('\n'),
      confirm: l10n.evaluationSubmit,
      dismiss: l10n.actionCancel,
    );
    if (!ok || !mounted) return;
    await _send(batch, courses);
  }

  /// 确认过之后交上去。[already]：登录过期之前已经交了的门数，给了就是接着交剩下的。
  Future<void> _send(EvaluationBatch batch, List<EvaluationCourse> courses, {int? already}) async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final result = await AsyncValue.guard(() => ref.read(campusActionsProvider).submitEvaluations(batch, courses));
    if (!mounted) return;
    setState(() => _submitting = false);
    ref.invalidate(undergradTranscriptProvider);
    if (result case AsyncError(:final error)) {
      final done = error is EvaluationSubmitStopped ? error.submitted : const <EvaluationCourse>[];
      final left = [for (final c in courses) if (!done.any((d) => d.id == c.id)) c];
      return _failed(l10n, error, resume: already != null ? null : () => _send(batch, left, already: done.length));
    }
    ScaffoldMessenger.of(context)
        .showRucSnackBar(l10n.evaluationSubmitted(courses.length + (already ?? 0)), replace: true);
  }

  /// [resume]：因为登录过期而停下的，登录回来接着做什么。
  Future<void> _failed(L10n l10n, Object error, {Future<void> Function()? resume}) async {
    final cause = error is EvaluationSubmitStopped ? error.cause : error;
    if (cause is ActionDeclined) return;
    if (cause is SessionExpired) {
      if (await signIn(context, ref, cause.system) && mounted) await resume?.call();
      return;
    }
    await showRucNotice(
      context,
      title: l10n.evaluationSubmitFailedTitle,
      body: errorReason(l10n, error),
      close: l10n.actionGotIt,
    );
  }
}

/// 几个批次之间切换。新的在前。
class _BatchPicker extends StatelessWidget {
  const _BatchPicker({required this.batches, required this.current, required this.onPick});

  final List<EvaluationBatch> batches;
  final EvaluationBatch current;
  final ValueChanged<EvaluationBatch> onPick;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
        child: Row(
          children: [
            for (final b in batches) ...[
              RucChip(label: b.name, selected: b == current, onPressed: () => onPick(b)),
              const SizedBox(width: Gap.s),
            ],
          ],
        ),
      );
}

/// 主角：还有几门没提交，哪天截止。与成绩页顶上那块同一种深色块。
class _Summary extends StatelessWidget {
  const _Summary({required this.round, required this.now, required this.status, required this.named});

  final EvaluationRound round;
  final DateTime now;

  /// 写不写批次名：上面已有批次可选时，选中的那个就是，不再重复。
  final bool named;

  /// 不能评的原因（还没开始、已结束、被禁评）。能评时为 null。
  final String? status;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final batch = round.batch;
    final soft = c.surface.withValues(alpha: 0.7);
    final left = batch.daysLeft(now);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.xl + 2),
      decoration: ShapeDecoration(color: c.textPrimary, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (named) ...[
            Text(batch.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.label.copyWith(color: soft)),
            const SizedBox(height: Gap.s),
          ],
          // 一行放不下（窄屏又放大了字号）时截止日期换到下一行，不省略件数的单位。
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: Gap.m,
            children: [
              round.forbidden
                  ? Text(status!, style: t.heading.copyWith(color: c.surface))
                  : RucNumberText(
                      '${round.pending.length}',
                      style: t.figureXL.copyWith(color: c.surface),
                      suffix: ' ${l10n.evaluationPendingUnit}',
                      suffixStyle: t.unit.copyWith(color: c.surface),
                    ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    status != null && !round.forbidden
                        ? status!
                        : left <= 0
                            ? l10n.evaluationLastDay
                            : l10n.evaluationDaysLeft(left),
                    style: t.rowTitle.copyWith(color: c.surface, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    l10n.evaluationDeadline(formatDate(l10n, batch.lastDay, now: now)),
                    style: t.rowMeta.copyWith(color: soft),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 一组课：组名（右侧可带一个文字动作），下面一门一行。
class _Section extends StatelessWidget {
  const _Section({
    required this.label,
    required this.courses,
    required this.onOpen,
    this.action,
    this.selected,
    this.onToggle,
  });

  final String label;
  final Widget? action;
  final List<EvaluationCourse> courses;
  final ValueChanged<EvaluationCourse> onOpen;

  /// 给了就是可勾选的一组，行首一个勾选圈。
  final Set<String>? selected;
  final ValueChanged<EvaluationCourse>? onToggle;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset - Gap.s, action == null ? Gap.s : 0),
          child: Row(
            children: [
              Expanded(child: Text(label, style: t.label)),
              ?action,
            ],
          ),
        ),
        RucColumnChanges(
          children: [
            for (final (i, course) in courses.indexed)
              RucGroupedItem(
                key: ValueKey('${course.id}'),
                first: i == 0,
                last: i == courses.length - 1,
                child: _CourseRow(
                  course: course,
                  checked: selected?.contains('${course.id}'),
                  onToggle: onToggle == null ? null : () => onToggle!(course),
                  onTap: () => onOpen(course),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// 一门课：课名，教师与课堂，保存过的给出总评分。
class _CourseRow extends StatelessWidget {
  const _CourseRow({required this.course, required this.onTap, this.checked, this.onToggle});

  final EvaluationCourse course;
  final VoidCallback onTap;

  /// null 表示这一行不能勾选。
  final bool? checked;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final meta = [course.teacher, course.className].where((s) => s.isNotEmpty).join(' · ');
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(checked == null ? Gap.l + 2 : Gap.xs, Gap.m, Gap.l, Gap.m),
        child: Row(
          children: [
            if (checked case final bool on)
              Semantics(
                checked: on,
                label: l10n.evaluationSelectCourse(course.name),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onToggle,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(child: RucTick(on: on)),
                  ),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(course.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta.copyWith(color: c.textSecondary)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: Gap.m),
            if (course.score case final score?)
              Text(score, style: t.figureM)
            else
              Icon(Icons.chevron_right_rounded, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}
