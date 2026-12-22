/// 研究生系统的「网上评教」（模块 `wspjapp`）。
///
/// 与本科不同的几处（2026-12-22 对着网页脚本与真实返回核过）：
///
/// - 没有单独的批次接口：待评课程（`xskcpjwjcx`）一次全给，每行自带批次（`PCWID`、
///   `PCMC`、`PJKSRQ`、`PJJSRQ`），批次由行归并出来。
/// - 列表只说交没交（`SFWCPJ`），不说有没有暂存。暂存过没有、多少分，要逐门读答案
///   （`loadPjjgmxxx`）才知道，读到的结果由 [withDraft] 并进行里。
/// - 暂存与提交是**同一个接口**（`pjjgxg`），只差 `ZTDM`：0 是暂存，99 是提交。提交
///   一次一门，并且要带上整份答案。
/// - 答案认的是**分值**（`DYFZ`），不是选项的 id。
library;

import 'dart:convert';

import '../evaluation.dart';
import 'timetable.dart';

export '../evaluation.dart';

/// 研究生系统拒绝了这次保存或提交，带着它的原话。
class GsappRejected implements Exception {
  const GsappRejected({required this.message, required this.code});

  final String message;
  final String code;

  @override
  String toString() => message.isEmpty ? 'GsappRejected(code=$code)' : message;
}

// ---------------------------------------------------------------------------
// 批次与课程
// ---------------------------------------------------------------------------

/// 列表里的一行读成它所属的批次。
EvaluationBatch gsappBatch(Map<String, dynamic> row) => EvaluationBatch(
      row,
      system: EvaluationSystem.graduate,
      id: gsappText(row['PCWID']),
      name: gsappText(row['PCMC']),
      start: evaluationTime(row['PJKSRQ'], 'PJKSRQ'),
      end: evaluationTime(row['PJJSRQ'], 'PJJSRQ'),
    );

const _saved = 'rucgo_saved';
const _score = 'rucgo_score';

/// 列表里的一行读成一门待评的课。行的 `WID` 是教学班的，同一个班两位教师是同一个，
/// 所以拿教学班、教师、问卷三样合起来认。
EvaluationCourse gsappCourse(Map<String, dynamic> row) => EvaluationCourse(
      row,
      id: [row['BJDM'], row['RKJSZGH'], row['WJWID']].join('/'),
      name: gsappText(row['KCMC']),
      teacher: gsappText(row['RKJSXM']),
      className: gsappText(row['BJMC']),
      saved: row[_saved] == true,
      submitted: '${row['SFWCPJ']}' == '1',
      score: row[_score] as String?,
    );

/// 待评课程的全部行。条数少于 `totalSize` 说明没取全，直接报错：少了的课会让待评门数、
/// 提交清单都不对。
List<Map<String, dynamic>> parseEvaluationRows(Map<String, dynamic> body) {
  final rows = gsappRows(body, 'xskcpjwjcx');
  final total = ((body['datas'] as Map)['xskcpjwjcx'] as Map)['totalSize'];
  if (total is num && total > rows.length) {
    throw FormatException('待评课程共 $total 条，一页只取到 ${rows.length} 条');
  }
  return rows;
}

/// 行里出现过的批次，开始晚的在前。
List<EvaluationBatch> batchesOf(List<Map<String, dynamic>> rows) =>
    {for (final row in rows) gsappBatch(row)}.toList()..sort((a, b) => b.start.compareTo(a.start));

List<EvaluationCourse> coursesOf(List<Map<String, dynamic>> rows, EvaluationBatch batch) => [
      for (final row in rows)
        if (gsappText(row['PCWID']) == batch.id) gsappCourse(row),
    ];

/// 把读到的答案并进课程里。
///
/// 必答题都答了才算「已保存」、可以提交。网页的暂存不检查必答题，在网页上存了一半的
/// 仍算未评，点进去接着填。
EvaluationCourse withDraft(
    EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers? answers) {
  if (answers == null) return course;
  final total = totalScore(form, answers);
  final complete = checkAnswers(batch, form, answers).isEmpty;
  return gsappCourse({
    ...course.raw,
    _saved: complete && !course.submitted,
    if (complete || course.submitted) _score: _number(total),
  });
}

/// 照 JavaScript 的写法：整数不带小数点。
String _number(num value) => value == value.roundToDouble() ? '${value.round()}' : '$value';

// ---------------------------------------------------------------------------
// 问卷
// ---------------------------------------------------------------------------

/// `loadWjxx.do` 的参数。
Map<String, String> questionnaireFields(EvaluationCourse course) => {'WJWID': _field(course.raw['WJWID'])};

/// `loadPjjgmxxx.do` 的参数：这门课填过的答案。
Map<String, String> answersFields(EvaluationCourse course) => {
      'BJDM': _field(course.raw['BJDM']),
      'PCWID': _field(course.raw['PCWID']),
      'WJWID': _field(course.raw['WJWID']),
      'BPRID': _field(course.raw['RKJSZGH']),
    };

String _field(Object? value) => value == null ? '' : '$value';

/// 五档从低到高的叫法，照问卷自己的说明：「从1分-5分分别对应非常不赞同、不赞同、
/// 一般、赞同、非常赞同」。满分 10 分的题也是五档（2、4、6、8、10）。
const _levels = ['非常不赞同', '不赞同', '一般', '赞同', '非常赞同'];

/// 「1、中文题目。 1.English title」：题号、中文、英文。
final _bilingual = RegExp(r'^\s*(\d+)、\s*(.+?)\s+\1\s*\.\s*(.+?)\s*$', dotAll: true);
final _numbered = RegExp(r'^\s*(\d+)、\s*(.+?)\s*$', dotAll: true);

/// 「一、中文标题 I.English title」。
final _bilingualHeading = RegExp(r'^\s*(.+?)\s+([IVX]+\s*\.\s*[A-Za-z].*?)\s*$', dotAll: true);

/// 一份问卷（`loadWjxx.do`）。选项有两处来源：题目指明了选项组（`XXZWID`）就取那一组
/// （`wjxxzxxList`），否则取题目自己的（`wjnrxxList`）。
Questionnaire parseGsappQuestionnaire(Map<String, dynamic> body) {
  final items = gsappList(body['wjnrList'], 'wjnrList');
  final own = gsappList(body['wjnrxxList'], 'wjnrxxList');
  final groups = gsappList(body['wjxxzxxList'], 'wjxxzxxList');
  final info = gsappList(body['wjList'], 'wjList');

  var position = 0;
  Question question(Map<String, dynamic> raw) {
    final text = _plain('${raw['NR'] ?? ''}');
    final hint = gsappText(raw['TXTS']);
    final heading = raw['LX'] == 0;
    String title;
    String? titleEn;
    var number = '';
    if (heading) {
      position = 0;
      final match = _bilingualHeading.firstMatch(text);
      title = match?.group(1) ?? text;
      titleEn = match?.group(2);
    } else {
      position++;
      if (_bilingual.firstMatch(text) case final match?) {
        number = match.group(1)!;
        title = match.group(2)!;
        titleEn = match.group(3);
      } else if (_numbered.firstMatch(text) case final match?) {
        number = match.group(1)!;
        title = match.group(2)!;
      } else {
        number = '$position';
        title = text;
      }
    }
    final group = gsappText(raw['XXZWID']);
    final options = group.isEmpty
        ? own.where((o) => o['WJNRWID'] == raw['WID'])
        : groups.where((o) => o['XXZWID'] == raw['XXZWID']);
    return Question(
      raw,
      id: raw['WID'],
      title: hint.isEmpty ? title : '$title（$hint）',
      titleEn: titleEn,
      number: number,
      role: heading
          ? QuestionRole.heading
          : raw['SFBD'] == 1
              ? QuestionRole.required
              : QuestionRole.optional,
      kind: switch (raw['LX']) {
        0 => null,
        1 => QuestionKind.single,
        3 => QuestionKind.text,
        // 2 是多选。系统的元数据里有这一型，网页却不画，不知道答案怎么存。
        final type => throw FormatException('题型 LX「$type」不认识'),
      },
      options: raw['LX'] == 1 ? _options(options.toList()) : const [],
      counted: raw['SFCYHZDF'] == 1,
      maxLength: raw['TXNRCD'] is int ? raw['TXNRCD'] as int : 1000,
    );
  }

  final questions = [for (final raw in items) question(raw)];
  if (!questions.any((q) => q.answerable)) throw const EmptyQuestionnaire();
  return Questionnaire(
    body,
    intro: info.isEmpty ? '' : _plain('${info.first['WJSM'] ?? ''}'),
    questions: questions,
  );
}

List<QuestionOption> _options(List<Map<String, dynamic>> rows) {
  num score(Map<String, dynamic> row) => switch (row['DYFZ']) {
        final num n => n,
        final other => throw FormatException('选项分值 DYFZ「$other」不是数'),
      };
  final ranked = {for (final row in rows) score(row)}.toList()..sort();
  return [
    for (final row in rows)
      QuestionOption(
        id: row['WID'],
        label: gsappText(row['XXMC']),
        level: ranked.length == 5 && rows.length == 5
            ? _levels[ranked.indexOf(score(row))]
            : gsappText(row['XXMC']),
        score: score(row),
        // 选了要不要写原因：1 可以不写，2 必须写。
        extra: switch ('${row['SFTXYY'] ?? ''}') {
          '1' => OptionText.optional,
          '2' => OptionText.required,
          _ => OptionText.none,
        },
      ),
  ];
}

/// 学校在后台用富文本框写的说明，去掉标签。
String _plain(String html) => html
    .replaceAll(RegExp(r'<br\s*/?>|</p>|</div>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&')
    .trim();

// ---------------------------------------------------------------------------
// 答案
// ---------------------------------------------------------------------------

/// 填过的答案（`loadPjjgmxxx.do`）。一处都没填过返回 null。
EvaluationAnswers? parseGsappAnswers(Map<String, dynamic> body, Questionnaire form) {
  final answers = EvaluationAnswers();
  for (final row in gsappList(body['pjjgmxList'], 'pjjgmxList')) {
    final q = form.question('${row['WJNRWID']}');
    if (q == null) continue;
    switch (q.kind) {
      case QuestionKind.single:
        final score = num.tryParse(gsappText(row['DF']));
        final option = score == null ? null : q.options.where((o) => o.score == score).firstOrNull;
        if (option == null) continue;
        answers.single[q.key] = option.key;
        final reason = gsappText(row['PJYY']);
        if (reason.isNotEmpty) answers.optionText[(q.key, option.key)] = reason;
      case QuestionKind.text:
        final text = _field(row['TXNR']);
        if (text.isNotEmpty) answers.text[q.key] = text;
      case QuestionKind.multiple || QuestionKind.pair || null:
        break;
    }
  }
  return answers.isEmpty ? null : answers;
}

/// `pjjgxg.do` 的参数。[submit] 为 true 是提交，否则是暂存。
///
/// 照网页：标题行也占一条；`DF` 发的是分值，网页从单选按钮的 `value` 里取，是字符串，
/// 没答是空串；星级评分（`GJSZ` 为 2）暂存时发的是数字。没写原因就没有 `PJYY`。`ZF`
/// 网页一律发 0。
Map<String, String> writeFields(
    EvaluationCourse course, Questionnaire form, EvaluationAnswers answers, {required bool submit}) {
  Object score(Question q) {
    final picked = q.options.where((o) => o.key == answers.single[q.key]).firstOrNull;
    if (picked == null) return '';
    return q.raw['GJSZ'] == 2 && !submit ? picked.score! : _number(picked.score!);
  }

  final row = course.raw;
  return {
    'XNXQDM': _field(row['XNXQDM']),
    'BJDM': _field(row['BJDM']),
    'PCWID': _field(row['PCWID']),
    'WJWID': _field(row['WJWID']),
    'BPRID': _field(row['RKJSZGH']),
    'BPRXM': _field(row['RKJSXM']),
    'KCDM': _field(row['KCDM']),
    'KCMC': _field(row['KCMC']),
    'BJMC': _field(row['BJMC']),
    'KKDW': _field(row['KKDW']),
    'ZTDM': submit ? '99' : '0',
    'ZF': '0',
    'PJJGMXJSON': jsonEncode([
      for (final q in form.questions)
        {
          'WJNRWID': q.id,
          'SFHZDF': q.raw['SFCYHZDF'] ?? 0,
          if (q.kind == QuestionKind.single) ...{
            'DF': score(q),
            if ((answers.optionText[(q.key, answers.single[q.key] ?? '')] ?? '').trim() case final reason
                when reason.isNotEmpty)
              'PJYY': reason,
          },
          if (q.kind == QuestionKind.text) 'TXNR': (answers.text[q.key] ?? '').trim(),
        },
    ]),
  };
}

/// 保存、提交的结果。`code` 是 1 才算成功；不是就抛 [GsappRejected]。
void checkWritten(Map<String, dynamic> body) {
  final datas = body['datas'];
  final result = datas is Map ? datas['pjjgxg'] : null;
  if (result is! Map) throw GsappRejected(message: gsappText(body['msg']), code: '${body['code']}');
  if (result['code'] != 1) throw GsappRejected(message: gsappText(result['msg']), code: '${result['code']}');
}
