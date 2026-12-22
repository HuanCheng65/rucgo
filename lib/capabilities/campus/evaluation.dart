/// 期末评教：看批次、课程、问卷，保存答案，提交。
///
/// 本科与研究生在两个系统里，规则一样，见 systems/evaluation.dart。确认卡上写的评分由学校
/// 的问卷与答案算出，不用应用的说法。
library;

import '../../state/campus_actions.dart';
import '../../state/evaluation.dart';
import '../../systems/evaluation.dart';
import '../capability.dart';
import 'common.dart';

List<Capability> evaluationCapabilities(CampusData data) {
  Future<EvaluationBatch> batchOf(Map<String, Object?> a) async {
    final id = a.need<String>('batch');
    return (await data.get(evaluationBatchesProvider.future)).where((b) => '${b.id}' == id).firstOrNull ??
        (throw invalid('没有评教批次 $id'));
  }

  Future<EvaluationSource> source(EvaluationBatch b) => data.read(evaluationSourceProvider(b.system));

  // 各门评到哪了每次现取：可能刚在评教页里变过。
  Future<List<EvaluationCourse>> courses(EvaluationBatch b) async {
    final repo = await source(b);
    if (await repo.evaluationForbidden(b)) {
      throw const CapabilityError(CapabilityError.notAvailable, '学校没有对你开放这一批评教');
    }
    return repo.evaluationCourses(b);
  }

  EvaluationCourse find(List<EvaluationCourse> all, String id) =>
      all.where((c) => '${c.id}' == id).firstOrNull ?? (throw invalid('这一批里没有课程 $id'));

  void writable(EvaluationBatch b, List<EvaluationCourse> picked) {
    if (!b.byIndicator) {
      throw const CapabilityError(CapabilityError.notAvailable, '这一批不按指标打分，要在网页上评');
    }
    if (!b.isOpen(DateTime.now())) throw refused('这一批评教不在开放时间内');
    if (picked.where((c) => c.submitted).firstOrNull case final done?) throw refused('「${done.name}」已提交，不能再改');
  }

  String label(EvaluationCourse c) => c.teacher.isEmpty ? c.name : '${c.name}（${c.teacher}）';

  // 一门课的评价写成一句：得分、各档选了几题、写了什么评语。
  String describe(Questionnaire form, EvaluationAnswers answers) {
    final levels = <String, int>{};
    final written = <String>[];
    for (final q in form.questions) {
      if (!q.answerable || !questionActive(form, answers, q)) continue;
      final picked = [?answers.single[q.key], ...?answers.multiple[q.key]];
      for (final o in q.options.where((o) => picked.contains(o.key))) {
        levels[o.level] = (levels[o.level] ?? 0) + 1;
        if (answers.optionText[(q.key, o.key)] case final t? when t.trim().isNotEmpty) written.add(t);
      }
      for (final t in [answers.text[q.key], answers.second[q.key]]) {
        if (t != null && t.trim().isNotEmpty) written.add(t);
      }
    }
    return [
      '${totalScore(form, answers)} 分',
      for (final MapEntry(:key, :value) in levels.entries) '$key $value 项',
      for (final t in written) '「${clip(t, 500)}」',
    ].join('，');
  }

  EvaluationAnswers read(Questionnaire form, Map<String, Object?> given) {
    final out = EvaluationAnswers();
    for (final MapEntry(:key, :value) in given.entries) {
      final q = form.question(key);
      if (q == null || !q.answerable) throw invalid('问卷里没有题目 $key');
      if (value is! Map) throw invalid('题目 $key 的答案要是对象');
      final v = value.cast<String, Object?>();
      final options = textsArg(v, 'options');
      if (options.where((id) => !q.options.any((o) => o.key == id)).firstOrNull case final bad?) {
        throw invalid('题目 $key 没有选项 $bad');
      }
      switch (q.kind!) {
        case QuestionKind.single:
          if (options.length > 1) throw invalid('题目 $key 是单选');
          if (options.isNotEmpty) out.single[key] = options.single;
        case QuestionKind.multiple:
          if (options.isNotEmpty) out.multiple[key] = options;
        case QuestionKind.pair || QuestionKind.text:
          if (options.isNotEmpty) throw invalid('题目 $key 是填空，要给 text');
      }
      for (final e in objectArg(v, 'optionText').entries) {
        if (!options.contains(e.key)) throw invalid('题目 $key 没有选 ${e.key}，不能附文字');
        out.optionText[(key, e.key)] = '${e.value ?? ''}';
      }
      for (final (name, target) in [('text', out.text), ('second', out.second)]) {
        final t = v.maybe<String>(name);
        if (t == null) continue;
        if (q.kind != QuestionKind.pair && (name == 'second' || q.kind != QuestionKind.text)) {
          throw invalid('题目 $key 没有 $name 这一栏');
        }
        if (q.maxLength case final max? when t.length > max) throw invalid('题目 $key 最多写 $max 字');
        target[key] = t;
      }
    }
    return out;
  }

  Map<String, Object?> write(Questionnaire form, EvaluationAnswers answers) => {
        for (final q in form.questions)
          if (q.answerable)
            if ([?answers.single[q.key], ...?answers.multiple[q.key]] case final options
                when options.isNotEmpty || answers.text[q.key] != null || answers.second[q.key] != null)
              q.key: {
                if (options.isNotEmpty) 'options': options,
                if ({
                  for (final o in options) o: ?answers.optionText[(q.key, o)],
                }
                    case final texts when texts.isNotEmpty)
                  'optionText': texts,
                'text': ?answers.text[q.key],
                'second': ?answers.second[q.key],
              },
      };

  Future<(EvaluationBatch, List<(EvaluationCourse, Questionnaire, EvaluationAnswers)>)> saving(Map<String, Object?> a) async {
    final batch = await batchOf(a);
    final given = objectsArg(a, 'items');
    final all = await courses(batch);
    final picked = [for (final g in given) find(all, g.need<String>('course'))];
    if (picked.toSet().length != picked.length) throw invalid('同一门课给了两份答案');
    writable(batch, picked);
    final repo = await source(batch);
    final out = <(EvaluationCourse, Questionnaire, EvaluationAnswers)>[];
    for (final (i, c) in picked.indexed) {
      final (form, _) = await repo.evaluationForm(batch, c);
      final answers = read(form, objectArg(given[i], 'answers'));
      for (final problem in checkAnswers(batch, form, answers)) {
        throw invalid(switch (problem) {
          MissingAnswer(:final question) => '「${c.name}」还有必答题没答：${question.key}（${question.title}）',
          MissingOptionText(:final question) => '「${c.name}」的题目 ${question.key} 选的这一项要附文字',
          AllSameOption() => '「${c.name}」各题不能都选同一档，这是学校的要求',
        });
      }
      out.add((c, form, answers));
    }
    return (batch, out);
  }

  Future<(EvaluationBatch, List<EvaluationCourse>)> submitting(Map<String, Object?> a) async {
    final batch = await batchOf(a);
    final ids = textsArg(a, 'courses').toSet();
    if (ids.isEmpty) throw invalid('courses 至少给一门');
    final all = await courses(batch);
    final picked = [for (final id in ids) find(all, id)];
    writable(batch, picked);
    if (picked.where((c) => !c.saved).firstOrNull case final c?) throw refused('「${c.name}」还没有保存评价');
    if (!await (await source(batch)).evaluationWindowOpen(batch)) throw refused('评教系统现在不接收提交');
    return (batch, picked);
  }

  return [
    Capability(
      name: 'evaluation.batches.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'evaluation:read',
      description: '评教批次，学期新的在前：[{id, name, start, end, open, supported, distinctRequired}]。open 是现在能不能评；'
          'supported 为 false 的要在网页上评；distinctRequired 为 true 的，一门课各题不能都选同一档。',
      run: (caller, a) => school(() async {
        final now = DateTime.now();
        return [
          for (final b in await data.get(evaluationBatchesProvider.future))
            {
              'id': '${b.id}',
              'name': b.name,
              'start': local(b.start),
              'end': local(b.end),
              'open': b.isOpen(now),
              'supported': b.byIndicator,
              'distinctRequired': b.distinctRequired,
            },
        ];
      }),
    ),
    Capability(
      name: 'evaluation.courses.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'evaluation:read',
      description: '一个批次 {batch} 里要评的课，一位教师一行：[{id, name, teacher, className, saved, submitted, score}]。'
          'score 是保存过的总分原文，没保存为 null。',
      run: (caller, a) => school(() async => [
            for (final c in await courses(await batchOf(a)))
              {
                'id': '${c.id}',
                'name': c.name,
                'teacher': c.teacher,
                'className': c.className,
                'saved': c.saved,
                'submitted': c.submitted,
                'score': c.score,
              },
          ]),
    ),
    Capability(
      name: 'evaluation.form.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'evaluation:read',
      description: '一门课的问卷 {batch, course}：{intro, fullScore, questions: [{id, title, kind, required, options: [{id, label, '
          'level, score, text}], parent, trigger, maxLength}], answers}。kind 是 single、multiple、text、pair（满意与不满意两栏）'
          '或 heading（只是标题）；选项的 text 是 none、optional 或 required（选了要附文字）；有 trigger 的题在 parent 选了那个选项时才答。'
          'answers 是保存过的答案，写法同 evaluation.save，没保存过为 null。',
      run: (caller, a) {
        final id = a.need<String>('course');
        return school(() async {
          final batch = await batchOf(a);
          final course = find(await courses(batch), id);
          final (form, answers) = await (await source(batch)).evaluationForm(batch, course);
          return {
            'intro': form.intro,
            'fullScore': form.fullScore,
            'questions': [
              for (final q in form.questions)
                {
                  'id': q.key,
                  'title': q.title,
                  'kind': q.answerable ? q.kind!.name : 'heading',
                  'required': q.role == QuestionRole.required,
                  'options': [
                    for (final o in q.options)
                      {'id': o.key, 'label': o.label, 'level': o.level, 'score': o.score, 'text': o.extra.name},
                  ],
                  'parent': q.parent,
                  'trigger': q.trigger,
                  'maxLength': q.maxLength,
                },
            ],
            'answers': answers == null ? null : write(form, answers),
          };
        });
      },
    ),
    Capability(
      name: 'evaluation.save',
      version: 1,
      consequence: Consequence.reversible,
      scope: 'evaluation:submit',
      verb: '保存',
      description: '保存几门课的评价 {batch, items: [{course, answers}]}，用户在确认卡上点头才保存，一次确认这几门。提交前可以反复改。'
          'answers 按题目 id 给：选择题 {options: [选项 id], optionText: {选项 id: 文字}}，填空 {text}，两栏的填空 {text, second}。'
          '每次要给全这门课的答案，会盖过之前保存的。返回 {saved: [课程 id]}。',
      summarize: (a) => school(() async {
        final (batch, items) = await saving(a);
        return [
          '保存「${batch.name}」${items.length} 门课的评价，提交前可以修改',
          for (final (c, form, answers) in items) '${label(c)}：${describe(form, answers)}',
        ].join('\n');
      }),
      run: (caller, a) async {
        final (batch, items) = await school(() => saving(a));
        final actions = await data.read(campusActionsProvider);
        // 一门一门来，不并发：学校对频繁请求会限流。
        return data.change(() async {
          final saved = <EvaluationCourse>[];
          for (final (c, form, answers) in items) {
            try {
              await school(() => actions.saveEvaluation(batch, c, form, answers, refresh: false));
            } on CapabilityError catch (e) {
              if (saved.isEmpty) rethrow;
              throw CapabilityError(e.code, '已保存 ${saved.map(label).join('、')}；「${c.name}」没有保存：${e.message}');
            }
            saved.add(c);
          }
          return {
            'saved': [for (final c in saved) '${c.id}'],
          };
        }, stale: [evaluationRoundProvider(batch)]);
      },
    ),
    Capability(
      name: 'evaluation.submit',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'evaluation:submit',
      verb: '提交评教',
      description: '提交几门已保存的评价 {batch, courses: [课程 id]}，用户在确认卡上点头才提交，提交后不能再改。返回 {submitted: [课程 id]}。',
      summarize: (a) => school(() async {
        final (batch, picked) = await submitting(a);
        final repo = await source(batch);
        final lines = <String>[];
        for (final c in picked) {
          final (form, answers) = await repo.evaluationForm(batch, c);
          if (answers == null) throw refused('没有读到「${c.name}」保存的评价');
          lines.add('${label(c)}：${describe(form, answers)}');
        }
        return ['提交「${batch.name}」${picked.length} 门课的评教，提交后不能修改', ...lines].join('\n');
      }),
      run: (caller, a) async {
        final (batch, picked) = await school(() => submitting(a));
        final actions = await data.read(campusActionsProvider);
        await data.change(() async {
          try {
            await actions.submitEvaluations(batch, picked);
          } on EvaluationSubmitStopped catch (e) {
            final cause = await school<Object?>(() => Future.error(e.cause)).then((_) => '', onError: (Object x) => x is CapabilityError ? x.message : '$x');
            throw refused([
              if (e.submitted.isNotEmpty) '已提交 ${e.submitted.map(label).join('、')}',
              '「${e.course.name}」提交失败：$cause',
            ].join('；'));
          }
        });
        return {
          'submitted': [for (final c in picked) '${c.id}'],
        };
      },
    ),
  ];
}
