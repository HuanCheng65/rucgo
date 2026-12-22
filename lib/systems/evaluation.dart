/// 期末评教：本科教务与研究生系统共用的模型和规则。
///
/// 两边网页的流程一样：批次 → 待评课程 → 每门课一份问卷，先保存（可反复改），再提交
/// （提交后不能改）。接口各写各的：本科在 `undergraduate/evaluation.dart`，研究生在
/// `graduate/evaluation.dart`，各自把返回读成这里的模型，界面与助手只认这里。
library;

/// 评教在哪个系统里。
enum EvaluationSystem { undergraduate, graduate }

/// 一个系统的评教接口。
abstract interface class EvaluationSource {
  /// 全部评教批次，学期新的在前。
  Future<List<EvaluationBatch>> evaluationBatches();

  /// 该批次是否已对本人禁止评教。
  Future<bool> evaluationForbidden(EvaluationBatch batch);

  /// 该批次里待评的课，一位教师一行。
  Future<List<EvaluationCourse>> evaluationCourses(EvaluationBatch batch);

  /// 一门课的问卷与保存过的答案（没保存过是 null）。
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course);

  /// 保存一门课的答案。可以反复保存，提交前都能改。
  Future<void> saveEvaluation(
      EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers);

  /// 此刻学校收不收提交。
  Future<bool> evaluationWindowOpen(EvaluationBatch batch);

  /// 提交几门已保存的课。提交后不能再改。一门一门提交的系统中途停下时抛
  /// [EvaluationSubmitStopped]。
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses);
}

/// 一次提交几门，前面的已经提交，到 [course] 这门失败了。
class EvaluationSubmitStopped implements Exception {
  const EvaluationSubmitStopped({required this.submitted, required this.course, required this.cause});

  final List<EvaluationCourse> submitted;
  final EvaluationCourse course;
  final Object cause;

  @override
  String toString() => '已提交 ${[for (final c in submitted) c.name].join('、')}；${course.name} 提交失败：$cause';
}

/// 学校给的时间，「2026-12-27 00:00:00」或「2027-03-01」。
DateTime evaluationTime(Object? raw, String field) {
  final text = '$raw'.trim();
  final parsed = DateTime.tryParse(text.replaceFirst(' ', 'T'));
  if (parsed == null) throw FormatException('评教批次的 $field「$raw」不是时间');
  return parsed;
}

/// 一个评教批次。
class EvaluationBatch {
  const EvaluationBatch(
    this.raw, {
    required this.system,
    required this.id,
    required this.name,
    required this.start,
    required this.end,
    this.byIndicator = true,
    this.distinctRequired = false,
  });

  /// 接口给的那一行。
  final Map<String, dynamic> raw;
  final EvaluationSystem system;
  final Object? id;
  final String name;
  final DateTime start;
  final DateTime end;

  /// 按指标打分。别的打分方式本应用不做，转网页。
  final bool byIndicator;

  /// 评价所给的选项不能完全一致。
  final bool distinctRequired;

  /// 最后一天。截止时间是零点整的（实测「2026-12-27 00:00:00」），按那一整天都还能
  /// 评算：只是本地的只读判断，真正能否提交以学校的时间检查为准。
  DateTime get lastDay => DateTime(end.year, end.month, end.day);

  DateTime get _closesAt {
    final midnight = end.hour == 0 && end.minute == 0 && end.second == 0;
    return midnight ? lastDay.add(const Duration(days: 1)) : end;
  }

  bool isOpen(DateTime now) => !now.isBefore(start) && now.isBefore(_closesAt);
  bool notStarted(DateTime now) => now.isBefore(start);

  /// 离截止还有几天：今天截止是 0。
  int daysLeft(DateTime now) => lastDay.difference(DateTime(now.year, now.month, now.day)).inDays;

  @override
  bool operator ==(Object other) => other is EvaluationBatch && '${other.id}' == '$id';

  @override
  int get hashCode => '$id'.hashCode;
}

/// 一门待评的课。同一课堂几位教师各一行。
class EvaluationCourse {
  const EvaluationCourse(
    this.raw, {
    required this.id,
    required this.name,
    required this.teacher,
    required this.className,
    required this.saved,
    required this.submitted,
    this.score,
  });

  /// 接口给的那一行。
  final Map<String, dynamic> raw;
  final Object? id;
  final String name;
  final String teacher;
  final String className;

  /// 保存过、可以提交。
  final bool saved;
  final bool submitted;

  /// 保存过的总评分，没保存时是 null。
  final String? score;

  @override
  bool operator ==(Object other) => other is EvaluationCourse && '${other.id}' == '$id';

  @override
  int get hashCode => '$id'.hashCode;
}

// ---------------------------------------------------------------------------
// 问卷
// ---------------------------------------------------------------------------

/// 题型。[pair] 是「满意的方面」「不满意的方面」两栏填空。
enum QuestionKind { single, multiple, pair, text }

/// 必答、选答，或只是一行标题。
enum QuestionRole { required, optional, heading }

/// 选了一个选项后要不要再写一段文字。
enum OptionText { none, optional, required }

class QuestionOption {
  const QuestionOption({
    required this.id,
    required this.label,
    required this.level,
    this.score,
    this.extra = OptionText.none,
    this.textHint = '',
  });

  final Object? id;
  String get key => '$id';

  /// 网页上显示的字，形如「A. 非常满意」「5分」。
  final String label;

  /// 这一档叫什么，形如「非常满意」。同一份问卷里各题的同一档叫法一样。
  final String level;

  /// 分值。没给就是 null。
  final num? score;

  final OptionText extra;
  final String textHint;

  bool get takesText => extra != OptionText.none;
  bool get needsText => extra == OptionText.required;
}

class Question {
  const Question(
    this.raw, {
    required this.id,
    required this.title,
    required this.role,
    required this.kind,
    this.titleEn,
    this.number = '',
    this.options = const [],
    this.parent,
    this.trigger,
    this.branches = false,
    this.counted = true,
    this.maxLength,
  });

  final Map<String, dynamic> raw;
  final Object? id;
  final QuestionRole role;

  /// 标题行是 null。
  final QuestionKind? kind;
  final List<QuestionOption> options;

  String get key => '$id';
  final String title;

  /// 学校给了双语题目时的英文那一半。
  final String? titleEn;
  final String number;

  /// 父题。
  final String? parent;

  /// 父题选了哪个选项才轮到本题。
  final String? trigger;

  /// 带子题：选了哪一项，决定哪些子题可答。
  final bool branches;

  /// 计入合计分。
  final bool counted;

  /// 填空最多写几个字，学校没给时是 null。
  final int? maxLength;

  bool get answerable => role != QuestionRole.heading;

  /// 分值最高的那一档，「非常满意」。
  QuestionOption? get best {
    if (options.isEmpty || options.any((o) => o.score == null)) return null;
    return options.reduce((a, b) => b.score! > a.score! ? b : a);
  }
}

/// 一门课的问卷。
class Questionnaire {
  const Questionnaire(this.raw, {required this.intro, required this.questions});

  final Map<String, dynamic> raw;

  /// 按网页显示的顺序。
  final List<Question> questions;

  /// 问卷导言。
  final String intro;

  Question? question(String key) => questions.where((q) => q.key == key).firstOrNull;

  /// 满分：各道单选、多选题最高档分值之和。
  num get fullScore => questions.fold<num>(0, (sum, q) => sum + (q.answerable && q.counted ? q.best?.score ?? 0 : 0));
}

/// 学校没给这门课配问卷，或者一道题也没有。网页里点开这门课也没有题、保存不了。
/// 这不是本应用读错了，重试也没用，要等学校配好。
class EmptyQuestionnaire implements Exception {
  const EmptyQuestionnaire();

  @override
  String toString() => 'EmptyQuestionnaire: 学校没有给这门课配置评价问卷（问卷 data 为空或没有题目）';
}

// ---------------------------------------------------------------------------
// 答案
// ---------------------------------------------------------------------------

/// 一门课填到哪了。键一律是 id 的字符串形式，往外发的时候换回原值。
class EvaluationAnswers {
  EvaluationAnswers({
    Map<String, String>? single,
    Map<String, List<String>>? multiple,
    Map<(String, String), String>? optionText,
    Map<String, String>? text,
    Map<String, String>? second,
  })  : single = single ?? {},
        multiple = multiple ?? {},
        optionText = optionText ?? {},
        text = text ?? {},
        second = second ?? {};

  /// 单选：题 → 选项。
  final Map<String, String> single;

  /// 多选：题 → 勾选的选项。
  final Map<String, List<String>> multiple;

  /// 选项后面附带的文字（网页的 `xxms_select`）。
  final Map<(String, String), String> optionText;

  /// 填空：「满意的方面」或唯一的一栏（`xxms`）。
  final Map<String, String> text;

  /// 填空的「不满意的方面」（`bxxms`）。网页里这一栏不碰就没有这个键，这里同样
  /// 只有填过（或回显过）才有。
  final Map<String, String> second;

  /// 一处都没答。
  bool get isEmpty =>
      single.isEmpty && multiple.isEmpty && text.values.every((t) => t.trim().isEmpty) && second.isEmpty;

  /// 自己答过的留着，没答的用 [base] 补上。
  EvaluationAnswers over(EvaluationAnswers base) => EvaluationAnswers(
        single: {...base.single, ...single},
        multiple: {for (final e in {...base.multiple, ...multiple}.entries) e.key: [...e.value]},
        optionText: {...base.optionText, ...optionText},
        text: {...base.text, ...text},
        second: {...base.second, ...second},
      );

  EvaluationAnswers copy() => EvaluationAnswers(
        single: {...single},
        multiple: {for (final e in multiple.entries) e.key: [...e.value]},
        optionText: {...optionText},
        text: {...text},
        second: {...second},
      );
}

/// 题目此刻能不能答（网页的 `istt` 取反）。
///
/// 父题是带子题的单选（[Question.branches]）且已经选了，子题只在选中的正是它的 [Question.trigger]
/// 时可答；其余情形下，有触发条件的子题不可答，没有的可答。网页回显答案时不重算这
/// 一项，回显后子题一直不可答，要再点一下父题才对；这里总是按当前的选择算。
bool questionActive(Questionnaire form, EvaluationAnswers answers, Question q) {
  final parent = q.parent == null ? null : form.question(q.parent!);
  if (parent != null && parent.branches && parent.kind == QuestionKind.single) {
    final picked = answers.single[parent.key];
    if (picked != null) return q.trigger == picked;
  }
  return q.trigger == null;
}

/// 新开一门课时预先填好的：必答的单选选分值最高的一档（「非常满意」），其余留空。
EvaluationAnswers defaultAnswers(Questionnaire form) => EvaluationAnswers(single: {
      for (final q in form.questions)
        if (q.role == QuestionRole.required && q.kind == QuestionKind.single && q.best != null)
          q.key: q.best!.key,
    });

/// 为什么这份问卷不能一键按默认答案保存。能的话是 null。
///
/// 默认答案只给得出必答单选的「最高一档」，其余必答题（多选、填空）、选了要再写
/// 一段的选项、要求选项不能全同的批次，都得本人来填。
String? defaultBlocker(EvaluationBatch batch, Questionnaire form) {
  if (!batch.byIndicator) return '不是按指标打分';
  if (batch.distinctRequired) return '选项不能完全一致';
  for (final q in form.questions) {
    if (q.role != QuestionRole.required || q.trigger != null) continue;
    if (q.kind != QuestionKind.single) return '${q.number} 不是单选';
    final best = q.best;
    if (best == null) return '${q.number} 的选项没有分值';
    if (best.needsText) return '${q.number} 的最高档要附文字';
  }
  return null;
}

/// 本地检查出的一处问题。
sealed class AnswerProblem {
  const AnswerProblem();
}

/// 必答题没答。
class MissingAnswer extends AnswerProblem {
  const MissingAnswer(this.question);
  final Question question;
}

/// 选了要附文字的选项却没写。
class MissingOptionText extends AnswerProblem {
  const MissingOptionText(this.question);
  final Question question;
}

/// 批次要求选项不能完全一致，而各题选的是同一档。
class AllSameOption extends AnswerProblem {
  const AllSameOption();
}

/// 保存前的本地检查，次序与题目一致。
List<AnswerProblem> checkAnswers(EvaluationBatch batch, Questionnaire form, EvaluationAnswers answers) {
  final problems = <AnswerProblem>[];
  for (final q in form.questions) {
    if (!q.answerable || !questionActive(form, answers, q)) continue;
    final required = q.role == QuestionRole.required;
    switch (q.kind!) {
      case QuestionKind.single:
        final picked = answers.single[q.key];
        if (picked == null) {
          if (required) problems.add(MissingAnswer(q));
        } else if (_needsText(q, picked, answers)) {
          problems.add(MissingOptionText(q));
        }
      case QuestionKind.multiple:
        final picked = answers.multiple[q.key] ?? const [];
        if (picked.isEmpty && required) problems.add(MissingAnswer(q));
        if (picked.any((o) => _needsText(q, o, answers))) problems.add(MissingOptionText(q));
      case QuestionKind.pair || QuestionKind.text:
        // 网页只看第一栏。
        if (required && (answers.text[q.key] ?? '').trim().isEmpty) problems.add(MissingAnswer(q));
    }
  }
  if (batch.distinctRequired) {
    final positions = <int>{};
    var count = 0;
    for (final q in form.questions) {
      if (q.role != QuestionRole.required || q.kind != QuestionKind.single) continue;
      if (!questionActive(form, answers, q)) continue;
      final picked = answers.single[q.key];
      if (picked == null) continue;
      count++;
      positions.add(q.options.indexWhere((o) => o.key == picked));
    }
    if (count > 1 && positions.length == 1) problems.add(const AllSameOption());
  }
  return problems;
}

bool _needsText(Question q, String option, EvaluationAnswers answers) =>
    q.options.any((o) => o.key == option && o.needsText) &&
    (answers.optionText[(q.key, option)] ?? '').trim().isEmpty;

/// 合计分：各道可答题所选选项的分值之和。
num totalScore(Questionnaire form, EvaluationAnswers answers) {
  num sum = 0;
  for (final q in form.questions) {
    if (!q.answerable || !q.counted || !questionActive(form, answers, q)) continue;
    final picked = switch (q.kind) {
      QuestionKind.single => [?answers.single[q.key]],
      QuestionKind.multiple => answers.multiple[q.key] ?? const <String>[],
      _ => const <String>[],
    };
    for (final o in q.options) {
      if (picked.contains(o.key)) sum += o.score ?? 0;
    }
  }
  return sum;
}
