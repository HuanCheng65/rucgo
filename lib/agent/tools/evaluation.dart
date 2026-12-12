import '../../systems/undergraduate/evaluation.dart';
import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 短编号 `pj_` 指的一门待评的课。
class EvaluationRef {
  const EvaluationRef(this.batch, this.course);

  final EvaluationBatch batch;
  final EvaluationCourse course;

  String get label => course.teacher.isEmpty ? course.name : '${course.name}（${course.teacher}）';
}

/// 选项上的字去掉「A. 」这样的序号：「非常满意」。
String _level(QuestionOption o) => o.label.replaceFirst(RegExp(r'^[A-Za-z][.．、]\s*'), '').trim();

/// 此刻开着的评教批次；没有就办不了。
Future<EvaluationBatch> _openBatch(ToolContext context) async {
  final batches = await context.data.evaluationBatches();
  return batches.where((b) => b.isOpen(context.now)).firstOrNull ??
      (throw const ToolUnavailable('现在没有开放的评教。'));
}

EvaluationProgress _progress(EvaluationCourse c) => c.submitted
    ? EvaluationProgress.submitted
    : c.saved
        ? EvaluationProgress.saved
        : EvaluationProgress.unsaved;

/// 一门课的答案写成一句话：各档选了几项、评语。
String _summary(Questionnaire form, EvaluationAnswers answers) {
  final counts = <String, int>{};
  for (final q in form.questions) {
    if (q.kind != QuestionKind.single || !q.answerable || !questionActive(form, answers, q)) continue;
    final picked = answers.single[q.key];
    final option = picked == null ? null : q.options.where((o) => o.key == picked).firstOrNull;
    if (option != null) counts[_level(option)] = (counts[_level(option)] ?? 0) + 1;
  }
  final texts = [
    for (final q in form.questions)
      if (q.kind == QuestionKind.text || q.kind == QuestionKind.pair)
        if ((answers.text[q.key] ?? '').trim() case final t when t.isNotEmpty) t,
  ];
  return [
    counts.length == 1 ? '各项都选「${counts.keys.single}」' : [for (final e in counts.entries) '「${e.key}」${e.value} 项'].join('、'),
    '总分 ${totalScore(form, answers)}/${form.fullScore}',
    if (texts.isNotEmpty) '评语：${texts.join('；')}',
  ].join('，');
}

/// 本科期末评教：列出待评的课，按用户说的档位保存。保存只是存进评教系统、还能改，
/// 后果按起草算；提交用 [EvaluationSubmitTool]。
///
/// 档位与评语只能来自用户的话：用户没说怎么评的课不填，评语用户没说就不写。批次要求
/// 各项不能都选同一档、或有必答的多选与填空的，按一个档位填不了，交给评教页。
class EvaluationFillTool extends AgentTool {
  const EvaluationFillTool();

  @override
  bool get writes => true;

  @override
  Consequence get consequence => Consequence.draft;

  @override
  String get name => 'evaluation_fill';

  @override
  String get returns =>
      '不给 ratings（只看）：{batch, last_day, courses: {id: string /* pj_ */, course, teacher, status, score?}[], levels?: string[], view?, note?}；给了：{saved: string[], not_saved?, missing?, next}';

  @override
  String get description => '本科期末评教。不给 ratings 时列出这一批要评的课（编号 pj_）、各门评到哪了、可选的档位（levels）。'
      'ratings（用户给）：每项是 {"course": "pj_…" 或 "all", "level": 档位, "comment": 评语}。'
      'level 取 levels 之一，各道单选题都选这一档；只能按用户的原话定（「都给满分」「都非常满意」取最高档），用户没说怎么评的课不要给，用 ask_user 问。'
      'comment 只写用户的原话，用户没说就不给；有必填的填空题而用户没给评语时，结果会写在 missing 里。'
      'course 为 all 时是所有还没保存的课。已保存的课要改时带 overwrite 为 true，只在用户要求改时这样做。'
      '这一步只保存、不提交，保存后还能改；用户要提交时用 evaluation_submit。'
      '要求各项不能都选同一档、或有必答的多选题的，助手填不了，结果会说明，那时请用户在评教页里填。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'ratings': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'course': {'type': 'string', 'description': 'pj_ 编号，或 all'},
                'level': {'type': 'string', 'description': '档位，取 levels 之一'},
                'comment': {'type': 'string', 'description': '评语，用户的原话'},
              },
              'required': ['course', 'level'],
            },
          },
          'overwrite': {'type': 'boolean', 'description': '改已保存的课，只在用户要求改时给 true'},
        },
      };

  @override
  Set<String> get sites => {Sites.undergraduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => EvaluationFillTopic(listing: args.raw['ratings'] == null);

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final data = context.data;
    final batch = await _openBatch(context);
    if (!batch.byIndicator) throw const ToolUnavailable('这一批评教不是按指标打分，助手填不了。请用户在评教页里填。');
    final round = await data.evaluationRound(batch);
    if (round.forbidden) throw const ToolUnavailable('这一批评教对用户本人关闭了（在禁评名单里），请用户联系教务。');
    final refs = {
      for (final c in round.courses) context.refs.put('pj', '${batch.id}/${c.id}', EvaluationRef(batch, c)): c,
    };
    final items = {
      for (final MapEntry(key: id, value: c) in refs.entries)
        id: EvaluationItem(course: c.name, teacher: c.teacher, progress: _progress(c), score: c.score),
    };
    final ratings = args.raw['ratings'];
    if (ratings == null) {
      final first = round.pending.firstOrNull;
      final levels = first == null ? const <String>[] : await _levels(context, batch, first);
      return ToolOutput(
        items: items,
        counts: {DataKind.evaluationCourses: refs.length},
        data: {
          'batch': batch.name,
          'last_day': '${batch.lastDay.month}月${batch.lastDay.day}日',
          'courses': [
            for (final MapEntry(key: id, value: c) in refs.entries)
              {'id': id, 'course': c.name, 'teacher': c.teacher, 'status': _statusText(c), 'score': ?c.score},
          ],
          if (levels.isNotEmpty) 'levels': levels,
          if (refs.isNotEmpty) 'view': viewLine(ViewLayout.list, refs.keys.toList()),
          if (round.pending.isEmpty) 'note': '这一批的课都已提交。',
        },
      );
    }
    if (ratings is! List) throw const ToolArgumentError('ratings 应是数组');
    final overwrite = args.flag('overwrite');
    final said = context.said.join('\n');
    final saved = <String>[];
    final skipped = <String>[];
    final missing = <String>[];
    for (final (i, raw) in ratings.indexed) {
      if (raw is! Map) throw ToolArgumentError('ratings 第 ${i + 1} 项应是对象');
      final r = ToolArgs(Map<String, dynamic>.from(raw));
      final target = r.string('course') ?? (throw ToolArgumentError('ratings 第 ${i + 1} 项缺 course'));
      final level = r.string('level') ?? (throw ToolArgumentError('ratings 第 ${i + 1} 项缺 level'));
      final comment = r.string('comment');
      if (comment != null && !said.contains(comment)) {
        throw ToolArgumentError('评语「$comment」不是用户的原话：评语只能照抄用户说的，用户没说就不给。');
      }
      final courses = target == 'all'
          ? [for (final c in round.courses) if (!c.saved && !c.submitted) c]
          : [context.refs.get<EvaluationRef>(target, '待评的课').course];
      for (final course in courses) {
        final label = EvaluationRef(batch, course).label;
        if (course.submitted) {
          skipped.add('$label：已提交，不能再改');
          continue;
        }
        if (course.saved && !overwrite) {
          skipped.add('$label：已保存过，用户要求改时带 overwrite 为 true');
          continue;
        }
        final Questionnaire form;
        try {
          (form, _) = await data.evaluationForm(batch, course);
        } on EmptyQuestionnaire {
          skipped.add('$label：学校没有给这门课配置问卷题目，暂时无法评价，等学校配好再评');
          continue;
        }
        final answers = EvaluationAnswers();
        String? blocker;
        for (final q in form.questions) {
          if (!q.answerable || q.role != QuestionRole.required || q.trigger != null) continue;
          switch (q.kind!) {
            case QuestionKind.single:
              final option = q.options.where((o) => _level(o) == level).firstOrNull;
              if (option == null) {
                blocker = '${q.number} 没有「$level」这一档，可选 ${[for (final o in q.options) _level(o)].join('、')}';
              } else if (option.needsText) {
                blocker = '${q.number} 选「$level」要另写说明';
              } else {
                answers.single[q.key] = option.key;
              }
            case QuestionKind.multiple:
              blocker = '${q.number} 是必答的多选题';
            case QuestionKind.text || QuestionKind.pair:
              if (comment == null) {
                missing.add('$label：有必填的评语（${q.title}），问用户要写什么');
                blocker = '';
              } else {
                answers.text[q.key] = comment;
              }
          }
          if (blocker != null) break;
        }
        if (blocker != null) {
          if (blocker.isNotEmpty) skipped.add('$label：$blocker，助手按一个档位填不了，请用户在评教页里填');
          continue;
        }
        // 选答的填空题：用户给了评语才写。
        if (comment != null) {
          for (final q in form.questions) {
            if ((q.kind == QuestionKind.text || q.kind == QuestionKind.pair) && q.role != QuestionRole.required) {
              answers.text[q.key] = comment;
              break;
            }
          }
        }
        final problems = checkAnswers(batch, form, answers);
        if (problems.any((p) => p is AllSameOption)) {
          skipped.add('$label：这一批要求各项不能都选同一档，助手不替用户换着选，请用户在评教页里填');
          continue;
        }
        if (problems.isNotEmpty) {
          skipped.add('$label：还有题目没答，请用户在评教页里填');
          continue;
        }
        await data.saveEvaluation(batch, course, form, answers);
        saved.add('$label：${_summary(form, answers)}');
      }
    }
    return ToolOutput(
      items: items,
      data: {
        'saved': saved,
        if (skipped.isNotEmpty) 'not_saved': skipped,
        if (missing.isNotEmpty) 'missing': missing,
        'next': '保存的只是草稿，还没有提交，保存后还能改；用户要提交时用 evaluation_submit。',
      },
    );
  }

  static String _statusText(EvaluationCourse c) => c.submitted ? '已提交' : (c.saved ? '已保存，未提交' : '未评');

  /// 一门课第一道必答单选题的各档，作为可选的档位。
  static Future<List<String>> _levels(ToolContext context, EvaluationBatch batch, EvaluationCourse course) async {
    final (form, _) = await context.data.evaluationForm(batch, course);
    final q = form.questions.where((q) => q.role == QuestionRole.required && q.kind == QuestionKind.single).firstOrNull;
    return q == null ? const [] : [for (final o in q.options) _level(o)];
  }
}

/// 提交评教。提交后不能再改，授权关按撤不回的操作处理。写给核对模型的话由这一刻从
/// 评教系统重新读出的答案写成，不用模型给的。
class EvaluationSubmitTool extends WriteTool {
  const EvaluationSubmitTool();

  @override
  Consequence get consequence => Consequence.irreversible;

  @override
  String get name => 'evaluation_submit';

  @override
  String get description => '提交已保存的评教。用户明确要求提交时才调用；用户只说评一下、填一下的，只用 evaluation_fill 保存。'
      'courses（用户给）：要提交的 pj_ 编号；不给是这一批所有已保存、未提交的课。提交后不能再改。'
      '是否要用户先确认由 App 决定：submitted 为 true 是已提交；有 waiting_for_user 是放到了待确认卡片上，照结果如实说。';

  @override
  String get returns =>
      '{submitted: boolean, courses?: string[], view?, waiting_for_user?: string /* 放到了待确认卡片上 */, not_authorized?: string, how_to_pass?: string, out_of_scope?, not_saved?, already_submitted?, note?}';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'courses': {'type': 'array', 'items': {'type': 'string'}, 'description': 'pj_ 编号；不给是所有已保存的'},
        },
      };

  @override
  Set<String> get sites => {Sites.undergraduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const EvaluationSubmitTopic();

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final data = context.data;
    final batch = await _openBatch(context);
    if (!await data.evaluationWindowOpen(batch)) throw const ToolUnavailable('评教系统此刻不收提交（不在提交时间内）。');
    // 现取：已保存、已提交的情况可能刚在评教页里变过。
    final round = await data.evaluationRound(batch);
    final byId = {for (final c in round.courses) '${c.id}': c};
    final asked = args.strings('courses');
    final targets = asked == null
        ? round.submittable
        : [
            for (final ref in asked)
              byId['${context.refs.get<EvaluationRef>(ref, '待评的课').course.id}'] ??
                  (throw ToolArgumentError('$ref 不在这一批的课里')),
          ];
    return _step(context, batch, targets);
  }

  /// 自动任务到点提交：只交 [batchName] 这一批里 [courses] 这几门（空是这一批所有已
  /// 保存的）。开着的批次不是这一批、要交的课不在这一批里，返回 [NoAction]，`out_of_scope`
  /// 写明哪里对不上。
  Future<Prepared> prepareScoped(ToolContext context, {required String batchName, required List<String> courses}) async {
    final data = context.data;
    final batch = await _openBatch(context);
    if (batch.name != batchName) {
      return NoAction(ToolOutput(data: {'submitted': false, 'out_of_scope': '开着的是「${batch.name}」'}));
    }
    if (!await data.evaluationWindowOpen(batch)) throw const ToolUnavailable('评教系统此刻不收提交（不在提交时间内）。');
    final round = await data.evaluationRound(batch);
    if (courses.isEmpty) return _step(context, batch, round.submittable);
    final missing = [for (final name in courses) if (!round.courses.any((c) => c.name == name)) name];
    if (missing.isNotEmpty) {
      return NoAction(ToolOutput(data: {'submitted': false, 'out_of_scope': '这一批里没有 ${missing.join('、')}'}));
    }
    return _step(context, batch, [for (final c in round.courses) if (courses.contains(c.name)) c]);
  }

  Future<Prepared> _step(ToolContext context, EvaluationBatch batch, List<EvaluationCourse> targets) async {
    final data = context.data;
    final unsaved = [for (final c in targets) if (!c.saved) EvaluationRef(batch, c).label];
    final done = [for (final c in targets) if (c.submitted) EvaluationRef(batch, c).label];
    if (targets.isEmpty || unsaved.isNotEmpty || done.isNotEmpty) {
      return NoAction(ToolOutput(data: {
        'submitted': false,
        if (targets.isEmpty) 'note': '没有已保存、待提交的课。先用 evaluation_fill 按用户的话保存。',
        if (unsaved.isNotEmpty) 'not_saved': unsaved,
        if (done.isNotEmpty) 'already_submitted': done,
      }));
    }
    final lines = <String>[];
    for (final c in targets) {
      final (form, answers) = await data.evaluationForm(batch, c);
      final label = EvaluationRef(batch, c).label;
      lines.add(answers == null ? '$label：评教系统里没有读到保存的答案' : '$label：${_summary(form, answers)}');
    }
    final describe = '提交「${batch.name}」${targets.length} 门课的评教';
    final id = context.refs.name('es', '${batch.id}');

    Future<ToolOutput> submit() async {
      await data.submitEvaluations(batch, targets);
      final result = ActionResult(kind: ActionKind.evaluationSubmit, title: batch.name, lines: lines, describe: describe);
      final card = ActionResultCard(result);
      return ToolOutput(
        items: {id: ActionResultItem(card)},
        cards: [card],
        data: {'submitted': true, 'courses': [for (final c in targets) EvaluationRef(batch, c).label], 'view': viewLine(ViewLayout.group, [id])},
      );
    }

    return WriteStep(
      intent: '$describe，提交后不能再改；${lines.join('；')}',
      execute: submit,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.evaluationSubmit,
          title: batch.name,
          lines: lines,
          confirm: confirm,
          describe: describe,
          run: submit,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {id: PendingActionItem(card)},
          cards: [card],
          data: {
            'submitted': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「提交评教」后才会提交。不要说已经提交。',
            'view': viewLine(ViewLayout.group, [id]),
          },
        );
      },
    );
  }
}
