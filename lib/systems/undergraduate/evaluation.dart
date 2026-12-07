/// 本科教务（强智 Njw2017）的期末评教，网页上的「学生教学评价」（资源码 XSMH2101）。
///
/// 流程与网页一致：批次 → 查是否被禁评 → 待评课程 → 每门课取问卷、逐门**保存** →
/// 在列表里勾选已保存的课**提交**。保存可以反复改，提交后不能再改。
///
/// 请求体一律照抄网页脚本（`student.teaching.evaluate.*.js`），连它**漏掉的键**也照
/// 漏：网页从列表行里取 `jczy012id`、`xsgl001id`，实测行里没有这两个键，
/// `JSON.stringify` 便把它们整个丢掉。这里同样是行里有才带，不补成 `null` 或空串。
/// 各处的 id 也原样转交，不转成字符串：服务端认的是它自己给的那个值。
library;

/// 教务明确拒绝了这次请求（`errorCode` 不是 `success`），带着它的原话。
///
/// [toString] 只给原话：它会照样显示给用户。没有原话时界面层用 [code] 说明。
class JwRejected implements Exception {
  const JwRejected({required this.message, required this.code});

  final String message;
  final String code;

  @override
  String toString() => message.isEmpty ? 'JwRejected(errorCode=$code)' : message;
}

/// 取出教务信封里的 `data`。不是成功就抛 [JwRejected]。
Object? jwData(Map<String, dynamic> body) {
  final code = '${body['errorCode']}';
  if (code != 'success') {
    throw JwRejected(message: '${body['errorMessage'] ?? ''}'.trim(), code: code);
  }
  return body['data'];
}

/// 分页查询返回的 `items`。条数少于 `rowCount` 说明没取全，直接报错：少了的课会让
/// 待评门数、提交清单都不对。
List<Map<String, dynamic>> jwItems(Map<String, dynamic> body, String what) {
  final data = jwData(body);
  if (data is! Map || data['items'] is! List) {
    throw FormatException('$what 的 data 里没有 items 数组：${data.runtimeType}');
  }
  final items = (data['items'] as List).cast<Map<String, dynamic>>();
  final count = data['rowCount'];
  if (count is num && count > items.length) {
    throw FormatException('$what 共 $count 条，一页只取到 ${items.length} 条');
  }
  return items;
}

/// 分页请求的 `page`，网页 `query.queryJSON` 拼出来的样子。[conditions] 是网页把
/// 「无筛选条件」编码出来的那一串。
Map<String, Object?> jwPage(String orderBy, String conditions, {int size = 100}) => {
      'pageIndex': 1,
      'pageSize': size,
      'orderBy': orderBy,
      'conditions': conditions,
    };

bool _truthy(Object? v) => v != null && v != '' && v != 0 && v != false;

/// 网页 `JSON.stringify` 会丢掉值为 `undefined` 的键。从 [from] 里抄 [key]，没有这个
/// 键就不抄。
void _copy(Map<String, Object?> to, String key, Map<String, dynamic> from, [String? as]) {
  if (from.containsKey(key)) to[as ?? key] = from[key];
}

DateTime _time(Object? raw, String field) {
  final text = '$raw'.trim();
  final parsed = DateTime.tryParse(text.replaceFirst(' ', 'T'));
  if (parsed == null) throw FormatException('评教批次的 $field「$raw」不是时间');
  return parsed;
}

// ---------------------------------------------------------------------------
// 批次与课程
// ---------------------------------------------------------------------------

/// 一个评教批次（`findYxPjpcList` 的一行）。
class EvaluationBatch {
  EvaluationBatch(this.raw)
      : name = '${raw['pjpc_name'] ?? ''}'.trim(),
        start = _time(raw['kssj'], 'kssj'),
        end = _time(raw['jssj'], 'jssj');

  final Map<String, dynamic> raw;

  /// 形如「2026-2027学年秋季学期期末评教」。
  final String name;
  final DateTime start;
  final DateTime end;

  /// `pjgl015id`，网页取的是行的 `id`。
  Object? get id => raw['id'];
  Object? get term => raw['jczy013id'];

  /// 打分方式：「1」按指标打分，「2」等级，「3」直接打总分。本应用只做「1」，另两种
  /// 网页的题目画法不同，转网页。
  bool get byIndicator => '${raw['pjdffscode']}' == '1';

  /// 评价所给的选项不能完全一致（`sfxxbt`）。
  bool get distinctRequired => '${raw['sfxxbt']}' == '1';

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

/// 批次清单，学期新的在前（服务端按 `jczy013id` 倒序给）。
List<EvaluationBatch> parseEvaluationBatches(Map<String, dynamic> body) =>
    [for (final row in jwItems(body, '评教批次')) EvaluationBatch(row)];

/// 该批次是否已对本人禁止评教：`findXsdPjkzInfo` 有任何一行就是。
bool parseEvaluationForbidden(Map<String, dynamic> body) => jwItems(body, '禁评名单').isNotEmpty;

/// 一门待评的课（`findXsdPjdataInfo` 的一行）。同一课堂几位教师各一行。
class EvaluationCourse {
  EvaluationCourse(this.raw);

  final Map<String, dynamic> raw;

  /// `ids`，也就是 `pjgl018id`。
  Object? get id => raw['ids'];
  String get name => '${raw['kc_name'] ?? ''}'.trim();
  String get teacher => '${raw['teacher_name'] ?? raw['teacher_names'] ?? ''}'.trim();
  String get className => '${raw['ktmc_name'] ?? ''}'.trim();
  bool get saved => '${raw['sfsavecode']}' == '1';
  bool get submitted => '${raw['sfsubmitcode']}' == '1';

  /// 保存过的总评分（`zpf`），没保存时是 null。
  String? get score => raw['zpf'] == null ? null : '${raw['zpf']}';

  @override
  bool operator ==(Object other) => other is EvaluationCourse && '${other.id}' == '$id';

  @override
  int get hashCode => '$id'.hashCode;
}

List<EvaluationCourse> parseEvaluationCourses(Map<String, dynamic> body) =>
    [for (final row in jwItems(body, '待评课程')) EvaluationCourse(row)];

// ---------------------------------------------------------------------------
// 请求体
// ---------------------------------------------------------------------------

/// `findXsdPjkzInfo`：网页把批次的学期与 id 放在 `custom` 里，展平到顶层。
Map<String, Object?> forbiddenQuery(EvaluationBatch batch, String conditions) => {
      'jczy013id': batch.term,
      'pjgl015id': batch.id,
      'page': jwPage('[{ "field": "jczy013id", "sortType": "desc"}]', conditions),
    };

/// `findXsdPjdataInfo`。
Map<String, Object?> coursesQuery(EvaluationBatch batch, String conditions) {
  final body = <String, Object?>{};
  _copy(body, 'pjgl014id', batch.raw);
  _copy(body, 'pjgl009id', batch.raw);
  _copy(body, 'pjgl003id', batch.raw);
  _copy(body, 'jczy013id', batch.raw);
  _copy(body, 'id', batch.raw, 'pjgl015id');
  body['page'] = jwPage('[{ "field": "ids", "sortType": "desc"}]', conditions);
  return body;
}

/// `findXspkZbdataInfo`：这门课该用哪份问卷。
Map<String, Object?> questionnaireQuery(EvaluationBatch batch, EvaluationCourse course) {
  final body = <String, Object?>{};
  _copy(body, 'id', batch.raw, 'pjgl015id');
  _copy(body, 'jczy013id', batch.raw);
  _copy(body, 'kkdwid', course.raw);
  _copy(body, 'kcdlcode', course.raw);
  _copy(body, 'pjgl004id', batch.raw);
  _copy(body, 'jczy010id', course.raw);
  _copy(body, 'sfxszbfs', batch.raw);
  _copy(body, 'pjgl011wjid', course.raw);
  return body;
}

/// `findPjAnswer`：回显保存过的答案。`pjgl018ids` 与 `pjgl021ids` 都取行的 `ids`。
Map<String, Object?> savedAnswersQuery(EvaluationBatch batch, EvaluationCourse course) {
  final body = <String, Object?>{};
  _copy(body, 'jczy013id', batch.raw);
  _copy(body, 'pjgl009id', batch.raw);
  _copy(body, 'id', batch.raw, 'pjgl015id');
  _copy(body, 'pjgl003id', batch.raw);
  _copy(body, 'jczy012id', course.raw);
  _copy(body, 'ids', course.raw, 'pjgl018ids');
  _copy(body, 'jczy007ids', course.raw);
  _copy(body, 'xsgl001id', course.raw);
  _copy(body, 'ids', course.raw, 'pjgl021ids');
  return body;
}

/// `findXswsczsjkz`：此刻是否在网上操作的时间范围内。
Map<String, Object?> windowQuery(EvaluationBatch batch) => {'jczy013id': batch.term};

/// 回空数组（或空）就是不在时间范围内，网页据此拦下提交。
bool parseWindowOpen(Map<String, dynamic> body) {
  final data = jwData(body);
  if (data == null) return false;
  if (data is! List) throw FormatException('操作时间检查的 data 不是数组：${data.runtimeType}');
  return data.isNotEmpty;
}

/// `PjjgSubmit`：一次提交勾选的几门。
Map<String, Object?> submitBody(EvaluationBatch batch, List<EvaluationCourse> courses) => {
      'pjgl015id': batch.id,
      'jczy013id': batch.term,
      'list': [
        for (final c in courses)
          {'pjgl018id': c.raw['ids'], 'jczy007id': c.raw['jczy007ids'], 'jczy010id': c.raw['jczy010id']},
      ],
    };

// ---------------------------------------------------------------------------
// 问卷
// ---------------------------------------------------------------------------

/// 题型（`tmlxcode`）。
enum QuestionKind { single, multiple, pair, text }

/// 题目类别（`tmlbcode`）：1 必答；2 选答、带子题；4 选答；3 父级题，只是一行标题。
enum QuestionRole { required, optional, heading }

class QuestionOption {
  QuestionOption(this.raw)
      : label = '${raw['showOption_name'] ?? raw['tmxx_name'] ?? ''}'.trim(),
        score = switch (raw['fz']) {
          final num n => n,
          final String s when s.trim().isNotEmpty => num.tryParse(s) ??
              (throw FormatException('选项分值「$s」不是数')),
          _ => null,
        };

  final Map<String, dynamic> raw;
  Object? get id => raw['id'];
  String get key => '$id';

  /// 形如「A. 非常满意」。
  final String label;

  /// 分值（`fz`）。没给就是 null。
  final num? score;

  /// 选了它还要填一段文字（`sfxmscode`），提示语见 [textHint]。
  bool get needsText => '${raw['sfxmscode']}' == '1';
  String get textHint => '${raw['xxgs_name'] ?? ''}'.trim();
}

class Question {
  Question(this.raw)
      : role = switch ('${raw['tmlbcode']}') {
          '1' => QuestionRole.required,
          '2' || '4' => QuestionRole.optional,
          '3' => QuestionRole.heading,
          final code => throw FormatException('题目类别 tmlbcode「$code」不认识'),
        },
        kind = switch (raw['tmlxcode']) {
          '1' => QuestionKind.single,
          '2' => QuestionKind.multiple,
          '3' => QuestionKind.pair,
          '4' => QuestionKind.text,
          // 父级题没有题型（实测 null）。
          _ when '${raw['tmlbcode']}' == '3' => null,
          final code => throw FormatException('题型 tmlxcode「$code」不认识'),
        },
        options = [
          for (final o in (raw['options'] as List? ?? const []).cast<Map<String, dynamic>>())
            QuestionOption(o),
        ];

  final Map<String, dynamic> raw;
  final QuestionRole role;

  /// 标题行是 null。
  final QuestionKind? kind;
  final List<QuestionOption> options;

  Object? get id => raw['id'];
  String get key => '$id';
  String get title => '${raw['tmname'] ?? ''}'.trim();

  /// 网页题号的写法：`fix` 加 `index`。
  String get number => '${raw['fix'] ?? ''}${raw['index'] ?? ''}'.trim();

  /// 父题（`pid`）。
  String? get parent => _truthy(raw['pid']) ? '${raw['pid']}' : null;

  /// 父题选了哪个选项才轮到本题（`pjczy01101id`）。
  String? get trigger => _truthy(raw['pjczy01101id']) ? '${raw['pjczy01101id']}' : null;

  bool get answerable => role != QuestionRole.heading;

  /// 分值最高的那一档，「非常满意」。
  QuestionOption? get best {
    if (options.isEmpty || options.any((o) => o.score == null)) return null;
    return options.reduce((a, b) => b.score! > a.score! ? b : a);
  }
}

/// 一门课的问卷（`findXspkZbdataInfo` 的 data）。
class Questionnaire {
  Questionnaire(this.raw)
      : questions = [
          for (final q in (raw['tmdata'] as List? ?? const []).cast<Map<String, dynamic>>()) Question(q),
        ];

  final Map<String, dynamic> raw;

  /// 按返回的顺序：网页就是照这个顺序画的（实测 22、23 题排在 12 题前面）。
  final List<Question> questions;

  /// 问卷导言（`wjdy`），说明匿名等事项。
  String get intro => '${raw['wjdy'] ?? ''}'.trim();

  Question? question(String key) => questions.where((q) => q.key == key).firstOrNull;

  /// 满分：各道单选、多选题最高档分值之和。
  num get fullScore => questions.fold<num>(0, (sum, q) => sum + (q.answerable ? q.best?.score ?? 0 : 0));
}

/// 学校没给这门课配问卷：`findXspkZbdataInfo` 的 data 是 null，或者一道题也没有。
/// 网页里点开这门课也只有一行「请选择您对（某某）老师的评价」，没有题、保存不了。
/// 这不是本应用读错了，重试也没用，要等学校配好。
class EmptyQuestionnaire implements Exception {
  const EmptyQuestionnaire();

  @override
  String toString() => 'EmptyQuestionnaire: 学校没有给这门课配置评价问卷（问卷 data 为空或没有题目）';
}

Questionnaire parseQuestionnaire(Map<String, dynamic> body) {
  final data = jwData(body);
  if (data == null) throw const EmptyQuestionnaire();
  if (data is! Map<String, dynamic>) {
    throw FormatException('问卷的 data 不是对象：${data.runtimeType}');
  }
  final tmdata = data['tmdata'];
  if (tmdata == null || (tmdata is List && tmdata.isEmpty)) throw const EmptyQuestionnaire();
  if (tmdata is! List) throw const FormatException('问卷里的题目（tmdata）不是列表');
  final form = Questionnaire(data);
  if (!form.questions.any((q) => q.answerable)) throw const EmptyQuestionnaire();
  return form;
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
/// 父题是带子题的单选（类别 2）且已经选了，子题只在选中的正是它的 [Question.trigger]
/// 时可答；其余情形下，有触发条件的子题不可答，没有的可答。网页回显答案时不重算这
/// 一项，回显后子题一直不可答，要再点一下父题才对；这里总是按当前的选择算。
bool questionActive(Questionnaire form, EvaluationAnswers answers, Question q) {
  final parent = q.parent == null ? null : form.question(q.parent!);
  if (parent != null && parent.role == QuestionRole.optional && '${parent.raw['tmlbcode']}' == '2' &&
      parent.kind == QuestionKind.single) {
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
  if (!batch.byIndicator) return 'pjdffscode=${batch.raw['pjdffscode']}';
  if (batch.distinctRequired) return 'sfxxbt';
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
    if (!q.answerable || !questionActive(form, answers, q)) continue;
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

/// 网页 `zbCleaning` 的产出：`optionAnswer`。
///
/// 标题行、不可答的子题、没勾的多选不产生条目；没答的选答单选仍推一条
/// `answer: ""`，没填的填空仍推一条 `xxms: ""`。文字照网页 `v-model.trim` 去掉首尾
/// 空白。必答题没答的情形由 [checkAnswers] 先拦下，这里遇到就报错。
List<Map<String, Object?>> optionAnswers(Questionnaire form, EvaluationAnswers answers) {
  final out = <Map<String, Object?>>[];
  for (final q in form.questions) {
    if (!q.answerable || !questionActive(form, answers, q)) continue;
    Object? option(String key) => q.options.firstWhere((o) => o.key == key).id;
    String extra(String key) => (answers.optionText[(q.key, key)] ?? '').trim();
    switch (q.kind!) {
      case QuestionKind.single:
        final picked = answers.single[q.key];
        if (picked == null && q.role == QuestionRole.required) {
          throw StateError('必答题 ${q.number} 没答就要保存');
        }
        out.add({
          'tmlxcode': q.raw['tmlxcode'],
          'id': q.id,
          'xxms': picked == null ? '' : extra(picked),
          'answer': picked == null ? '' : option(picked),
          'zbbh': q.raw['tmbh'],
        });
      case QuestionKind.multiple:
        final picked = answers.multiple[q.key] ?? const [];
        if (picked.isEmpty && q.role == QuestionRole.required) {
          throw StateError('必答题 ${q.number} 没答就要保存');
        }
        for (final key in picked) {
          out.add({
            'tmlxcode': q.raw['tmlxcode'],
            'id': q.id,
            'xxms': extra(key),
            'answer': option(key),
            'zbbh': q.raw['tmbh'],
          });
        }
      case QuestionKind.pair:
        out.add({
          'tmlxcode': q.raw['tmlxcode'],
          'id': q.id,
          'xxms': (answers.text[q.key] ?? '').trim(),
          if (answers.second[q.key] case final second?) 'bxxms': second.trim(),
          'answer': '',
          'zbbh': q.raw['tmbh'],
        });
      case QuestionKind.text:
        out.add({
          'tmlxcode': q.raw['tmlxcode'],
          'id': q.id,
          'xxms': (answers.text[q.key] ?? '').trim(),
          'answer': '',
          'zbbh': q.raw['tmbh'],
        });
    }
  }
  return out;
}

/// `addUpdateXspkAnswer` 的请求体：网页评价对话框的整个 `form`。
///
/// 各项的来处照网页：批次给学期与几个 `pjgl0xx`；列表行给教师、`ids`（同时作
/// `pjgl018ids` 与 `pjgl021ids`）与 `sfkzfeq`；问卷给 `pjgl010id`。`isdj` 是布尔
/// （按指标打分时为 false）。建议题（`jydata`）网页界面上注释掉了，但仍按它推空答案。
Map<String, Object?> saveBody(
    EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers) {
  if (!batch.byIndicator) throw StateError('打分方式 ${batch.raw['pjdffscode']} 不走这个接口');
  final body = <String, Object?>{
    'pjtype': '1',
    'sfSubmit': '0',
    'jyAnswer': [
      for (final jy in (form.raw['jydata'] as List? ?? const []).cast<Map<String, dynamic>>())
        {'id': jy['id'], 'jylxcode': jy['jylxcode'], 'answer': '${jy['jylxcode']}' == '2' ? <Object?>[] : ''},
    ],
    'optionAnswer': optionAnswers(form, answers),
  };
  _copy(body, 'pjgl010id', form.raw);
  body['isdj'] = false;
  _copy(body, 'jczy012id', course.raw);
  _copy(body, 'jczy013id', batch.raw);
  _copy(body, 'jczy007ids', course.raw);
  _copy(body, 'pjgl003id', batch.raw);
  _copy(body, 'id', batch.raw, 'pjgl015id');
  _copy(body, 'ids', course.raw, 'pjgl018ids');
  _copy(body, 'pjgl009id', batch.raw);
  _copy(body, 'ids', course.raw, 'pjgl021ids');
  _copy(body, 'xsgl001id', course.raw);
  _copy(body, 'pjgl014id', batch.raw);
  _copy(body, 'sfkzfeq', course.raw);
  _copy(body, 'sfxxbt', batch.raw);
  return body;
}

/// 回显保存过的答案（`findPjAnswer` 的 data）。没保存过时 data 为空，返回 null。
///
/// 照网页的读法：单选在 `pjzbAnswer[0]` 的 `zb1…zb60`（题）与 `zbval1…zbval60`（选
/// 项）里；多选与填空在 `dcAnswer` 里，多选一项一行，填空的两栏是 `tmname`、`tmname2`。
EvaluationAnswers? parseSavedAnswers(Map<String, dynamic> body, Questionnaire form) {
  final data = jwData(body);
  if (data == null || (data is Map && data.isEmpty) || (data is List && data.isEmpty)) return null;
  if (data is! Map) throw FormatException('已保存答案的 data 不是对象：${data.runtimeType}');
  final answers = EvaluationAnswers();
  final zb = data['pjzbAnswer'];
  if (zb is List && zb.isNotEmpty) {
    final row = zb.first as Map;
    for (var i = 1; i < 61; i++) {
      final q = row['zb$i'] == null ? null : form.question('${row['zb$i']}');
      final value = row['zbval$i'];
      if (q == null || q.kind != QuestionKind.single || !_truthy(value)) continue;
      answers.single[q.key] = '$value';
    }
  }
  final dc = data['dcAnswer'];
  if (dc is List) {
    for (final row in dc.cast<Map>()) {
      final q = form.question('${row['pjgl011id']}');
      if (q == null) continue;
      switch (q.kind) {
        case QuestionKind.multiple:
          final option = '${row['pjgl01101id']}';
          (answers.multiple[q.key] ??= []).add(option);
          if (row['tmname'] != null) answers.optionText[(q.key, option)] = '${row['tmname']}';
        case QuestionKind.pair || QuestionKind.text:
          answers.text[q.key] = '${row['tmname'] ?? ''}';
          if (row['tmname2'] != null) answers.second[q.key] = '${row['tmname2']}';
        case QuestionKind.single || null:
          break;
      }
    }
  }
  return answers;
}
