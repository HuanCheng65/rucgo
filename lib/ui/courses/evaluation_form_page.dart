import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../state/evaluation.dart';
import '../../systems/evaluation.dart';
import '../async_view.dart';
import '../failure.dart';
import 'course_figure.dart';

/// 一门课的评价：问卷导言（收起），各题，底部合计分与「保存」。
///
/// 新开的课，必答的单选预先选好分值最高的一档，选答题与意见留空；保存过的回显
/// 保存的答案。改了没保存就返回，答案留在内存里，再点进来还在。不可评（已提交、
/// 不在时间内）时只读。
class EvaluationFormPage extends ConsumerStatefulWidget {
  const EvaluationFormPage({super.key, required this.batch, required this.course, required this.editable});

  final EvaluationBatch batch;
  final EvaluationCourse course;
  final bool editable;

  @override
  ConsumerState<EvaluationFormPage> createState() => _EvaluationFormPageState();
}

class _EvaluationFormPageState extends ConsumerState<EvaluationFormPage> {
  EvaluationAnswers? _answers;

  /// 本地检查没过的题。
  Set<String> _problems = {};

  bool _saving = false;
  bool _introOpen = false;

  final _anchors = <String, GlobalKey>{};

  String get _draftKey => EvaluationDrafts.key(widget.batch, widget.course);

  /// 拿到问卷后定一次起点：没保存的草稿 → 保存过的 → 预选的默认答案。只读时不给
  /// 默认答案：那会看起来像是已经这样评过。
  EvaluationAnswers _start(Questionnaire form, EvaluationAnswers? saved) =>
      _answers ??= (widget.editable ? ref.read(evaluationDraftsProvider)[_draftKey]?.copy() : null) ??
          saved?.copy() ??
          (widget.editable ? defaultAnswers(form) : EvaluationAnswers());

  void _change(void Function(EvaluationAnswers a) edit, String question) {
    setState(() {
      edit(_answers!);
      _problems = {..._problems}..remove(question);
    });
    ref.read(evaluationDraftsProvider.notifier).put(_draftKey, _answers!.copy());
  }

  /// [again]：刚登录回来接着存的，再说要登录就不再重来。
  Future<void> _save(Questionnaire form, {bool again = false}) async {
    final l10n = L10n.of(context);
    final answers = _answers!;
    final problems = checkAnswers(widget.batch, form, answers);
    if (problems.isNotEmpty) {
      setState(() => _problems = {
            for (final p in problems)
              if (p case MissingAnswer(:final question) || MissingOptionText(:final question)) question.key,
          });
      final message = switch (problems.first) {
        MissingAnswer(:final question) => l10n.evaluationMissing(question.number),
        MissingOptionText(:final question) => l10n.evaluationMissingText(question.number),
        AllSameOption() => l10n.evaluationAllSame,
      };
      final first = switch (problems.first) {
        MissingAnswer(:final question) || MissingOptionText(:final question) => _anchors[question.key]?.currentContext,
        AllSameOption() => null,
      };
      if (first != null && first.mounted) {
        await Scrollable.ensureVisible(first,
            duration: Motion.of(context, Motion.page), curve: Motion.pageCurve, alignment: 0.2);
      }
      if (!mounted) return;
      unawaited(HapticFeedback.lightImpact());
      ScaffoldMessenger.of(context).showRucSnackBar(message, replace: true);
      return;
    }
    setState(() => _saving = true);
    final result = await AsyncValue.guard(() => ref
        .read(campusActionsProvider)
        .saveEvaluation(widget.batch, widget.course, form, answers));
    if (!mounted) return;
    setState(() => _saving = false);
    switch (result) {
      case AsyncData():
        ref.read(evaluationDraftsProvider.notifier).drop(_draftKey);
        Navigator.of(context).pop(true);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(error: SessionExpired(:final system)):
        if (await signIn(context, ref, system) && mounted && !again) await _save(form, again: true);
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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final value = ref.watch(evaluationFormProvider((widget.batch, widget.course)));
    final loaded = value.value;
    final form = loaded?.$1;
    if (loaded != null) _start(loaded.$1, loaded.$2);
    final meta = [widget.course.teacher, widget.course.className].where((s) => s.isNotEmpty).join(' · ');

    return Scaffold(
      body: RucPage(
        title: widget.course.name,
        longTitle: true,
        header: meta.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(bottom: Gap.m),
                child: Text(meta, style: t.label),
              ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xl),
        bottomBar: form == null || !widget.editable
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, Gap.l),
                child: Row(
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l10n.evaluationTotal, style: t.rowMeta.copyWith(color: c.textSecondary)),
                        CourseFigure(_score(totalScore(form, _answers!)), style: t.figureM),
                      ],
                    ),
                    const SizedBox(width: Gap.xl),
                    Expanded(
                      child: RucButton(
                        label: l10n.evaluationSave,
                        primary: true,
                        busy: _saving,
                        onPressed: () => _save(form),
                      ),
                    ),
                  ],
                ),
              ),
        children: [
          if (value case AsyncError(error: EmptyQuestionnaire()) when !value.isLoading)
            RucMessage(
              icon: Icons.assignment_late_outlined,
              text: l10n.evaluationNoQuestionnaire,
              detail: l10n.evaluationNoQuestionnaireDetail,
              actionLabel: l10n.actionRetry,
              onAction: () => ref.invalidate(evaluationFormProvider((widget.batch, widget.course))),
            )
          else
            RucAsync(
              value: value,
              onRetry: () => ref.invalidate(evaluationFormProvider((widget.batch, widget.course))),
              data: (_) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _body(context, form!),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _body(BuildContext context, Questionnaire form) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final answers = _answers!;
    final out = <Widget>[];

    if (form.intro.isNotEmpty) {
      out
        ..add(RucGroupedItem(
          first: true,
          last: true,
          child: InkWell(
            onTap: () => setState(() => _introOpen = !_introOpen),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l + 2, Gap.m, Gap.l, Gap.m),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(l10n.evaluationIntro, style: t.rowTitle)),
                      AnimatedRotation(
                        turns: _introOpen ? 0.5 : 0,
                        // 与下面那段的展开、收起同一个节奏。
                        duration: Motion.of(context, _introOpen ? Motion.enter : Motion.exit),
                        curve: Motion.enterCurve,
                        child: Icon(Icons.expand_more_rounded, color: c.textTertiary),
                      ),
                    ],
                  ),
                  RucExpand(
                    open: _introOpen,
                    builder: (context) => Padding(
                      padding: const EdgeInsets.only(top: Gap.s),
                      child: Text(form.intro, style: t.body.copyWith(color: c.textSecondary)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ))
        ..add(const SizedBox(height: Gap.m));
    }

    // 连着的题合成一块白底；标题行（父级题）断开，自己写成组名。
    var run = <Question>[];
    void flush() {
      for (final (i, q) in run.indexed) {
        out.add(RucGroupedItem(
          first: i == 0,
          last: i == run.length - 1,
          child: RucExpand(
            open: questionActive(form, answers, q),
            builder: (context) => _QuestionView(
              key: _anchors.putIfAbsent(q.key, GlobalKey.new),
              question: q,
              answers: answers,
              editable: widget.editable,
              problem: _problems.contains(q.key),
              onChange: (edit) => _change(edit, q.key),
            ),
          ),
        ));
      }
      if (run.isNotEmpty) out.add(const SizedBox(height: Gap.m));
      run = [];
    }

    for (final q in form.questions) {
      if (q.answerable) {
        run.add(q);
        continue;
      }
      flush();
      out.add(Padding(
        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, Gap.s),
        child: Text([q.number, _title(context, q)].where((s) => s.isNotEmpty).join(' '), style: t.label),
      ));
    }
    flush();
    return out;
  }
}

/// 学校给了双语题目时，跟着界面的语言显示一种。
String _title(BuildContext context, Question q) =>
    Localizations.localeOf(context).languageCode == 'en' ? q.titleEn ?? q.title : q.title;

/// 分数写成「92.5」「100」，不写「100.0」。
String _score(num value) {
  final rounded = (value * 100).round() / 100;
  return rounded == rounded.roundToDouble() ? '${rounded.round()}' : '$rounded';
}

/// 一道题：题号与题目，下面是作答处。没答的必答题题目下写一行红字。
class _QuestionView extends StatelessWidget {
  const _QuestionView({
    super.key,
    required this.question,
    required this.answers,
    required this.editable,
    required this.problem,
    required this.onChange,
  });

  final Question question;
  final EvaluationAnswers answers;
  final bool editable;
  final bool problem;
  final ValueChanged<void Function(EvaluationAnswers)> onChange;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final q = question;
    final key = q.key;
    final Widget input = switch (q.kind!) {
      QuestionKind.single => _Choices(
          options: q.options,
          picked: {?answers.single[key]},
          enabled: editable,
          onTap: (o) => onChange((a) {
            // 单选再点一次不取消，与网页一致。
            a.single[key] = o;
          }),
        ),
      QuestionKind.multiple => _Choices(
          options: q.options,
          picked: {...?answers.multiple[key]},
          enabled: editable,
          onTap: (o) => onChange((a) {
            final list = a.multiple[key] ??= [];
            list.contains(o) ? list.remove(o) : list.add(o);
          }),
        ),
      QuestionKind.pair => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TextInput(
              label: l10n.evaluationSatisfied,
              value: answers.text[key] ?? '',
              maxLength: 250,
              enabled: editable,
              onChanged: (v) => onChange((a) => a.text[key] = v),
            ),
            const SizedBox(height: Gap.m),
            _TextInput(
              label: l10n.evaluationUnsatisfied,
              value: answers.second[key] ?? '',
              maxLength: 250,
              enabled: editable,
              onChanged: (v) => onChange((a) => a.second[key] = v),
            ),
          ],
        ),
      QuestionKind.text => _TextInput(
          value: answers.text[key] ?? '',
          maxLength: q.maxLength ?? 500,
          enabled: editable,
          onChanged: (v) => onChange((a) => a.text[key] = v),
        ),
    };
    // 选了要附文字的选项：在选项下面给一栏。
    final picked = switch (q.kind) {
      QuestionKind.single => [?answers.single[key]],
      QuestionKind.multiple => answers.multiple[key] ?? const <String>[],
      _ => const <String>[],
    };
    bool extra(QuestionOption o) => o.takesText && picked.contains(o.key);

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l + 2, Gap.m, Gap.l, Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text.rich(
            TextSpan(children: [
              if (q.number.isNotEmpty) TextSpan(text: '${q.number} ', style: TextStyle(color: c.textSecondary)),
              TextSpan(text: _title(context, q)),
              if (q.role == QuestionRole.required && editable) TextSpan(text: ' *', style: TextStyle(color: c.brand)),
            ]),
            style: t.rowTitle,
          ),
          const SizedBox(height: Gap.s + 2),
          input,
          for (final o in q.options)
            if (o.takesText)
              RucExpand(
                key: ValueKey(o.key),
                open: extra(o),
                builder: (_) => Padding(
                  padding: const EdgeInsets.only(top: Gap.m),
                  child: _TextInput(
                    label: o.textHint.isEmpty ? o.label : '${o.label}（${o.textHint}）',
                    value: answers.optionText[(key, o.key)] ?? '',
                    maxLength: 250,
                    enabled: editable,
                    onChanged: (v) => onChange((a) => a.optionText[(key, o.key)] = v),
                  ),
                ),
              ),
          RucMaybe(
            child: problem
                ? Padding(
                    padding: const EdgeInsets.only(top: Gap.s),
                    child: Text(q.options.any(extra) ? l10n.evaluationFillText : l10n.evaluationAnswerThis,
                        style: t.rowMeta.copyWith(color: c.brand)),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// 选项平铺成胶囊，与办事表单的选项同一种：选中黑底白字，其余浅灰底。各档只是分数
/// （「1分」到「5分」）时等宽排成一行，十几道题的同一档上下对齐。
class _Choices extends StatelessWidget {
  const _Choices({required this.options, required this.picked, required this.enabled, required this.onTap});

  final List<QuestionOption> options;
  final Set<String> picked;
  final bool enabled;
  final ValueChanged<String> onTap;

  static final _scoreLabel = RegExp(r'^\d{1,3}\s*分$');

  @override
  Widget build(BuildContext context) {
    if (options.length <= 5 && options.every((o) => _scoreLabel.hasMatch(o.label))) {
      return Row(
        children: [
          for (final (i, o) in options.indexed) ...[
            if (i > 0) const SizedBox(width: Gap.s),
            Expanded(child: _chip(context, o, inset: Gap.xs)),
          ],
        ],
      );
    }
    return Wrap(
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [for (final o in options) _chip(context, o, inset: Gap.l)],
    );
  }

  Widget _chip(BuildContext context, QuestionOption o, {required double inset}) {
    final c = context.colors;
    final t = context.type;
    final on = picked.contains(o.key);
    return TweenAnimationBuilder<double>(
      // 0 是没选，1 是选中；底色与字色一起过去。
      tween: Tween(end: on ? 1 : 0),
      duration: Motion.press,
      curve: Motion.pressCurve,
      builder: (context, v, _) => Material(
        color: Color.lerp(c.surfaceMuted, c.textPrimary, v),
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: !enabled
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap(o.key);
                },
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: inset, vertical: Gap.s),
            child: Text(
              o.label,
              textAlign: TextAlign.center,
              // 字号行高两态相同，选中时胶囊不变高。
              style: t.rowTitle.copyWith(
                color: Color.lerp(enabled ? c.textPrimary : c.textSecondary, c.surface, v),
                fontWeight: on ? t.button.fontWeight : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一栏文字：浅灰底，上面可带一个小标题。
class _TextInput extends StatefulWidget {
  const _TextInput({
    this.label,
    required this.value,
    required this.maxLength,
    required this.enabled,
    required this.onChanged,
  });

  final String? label;
  final String value;
  final int maxLength;
  final bool enabled;
  final ValueChanged<String> onChanged;

  @override
  State<_TextInput> createState() => _TextInputState();
}

class _TextInputState extends State<_TextInput> {
  late final _controller = TextEditingController(text: widget.value);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.label case final label?) ...[
          Text(label, style: t.rowMeta.copyWith(color: c.textSecondary)),
          const SizedBox(height: Gap.xs),
        ],
        RucTextField(
          controller: _controller,
          onChanged: widget.onChanged,
          readOnly: !widget.enabled,
          style: t.body,
          minLines: 1,
          maxLines: 6,
          maxLength: widget.maxLength,
          keyboardType: TextInputType.multiline,
          hint: widget.enabled ? l10n.evaluationTextHint : null,
          padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.m),
        ),
      ],
    );
  }
}
