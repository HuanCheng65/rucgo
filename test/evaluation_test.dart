import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';

/// 样本照 2026-11-30 用本科身份实测的结构编：批次与课程行的键与真实返回一一对应
/// （课程行里没有 `jczy012id`、`xsgl001id`），问卷是普通课那一份的形状——11 道
/// 必答五档单选（满分 100）、5 道选答单选（分值 0）、一道父级题「意见和建议」下挂
/// 6 道两栏填空，题目顺序与返回一致（22、23 题排在 12 题前面）。
Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/evaluation_$name.json').readAsStringSync());

void main() {
  final batches = parseEvaluationBatches(_fixture('batches'));
  final fall = batches.first;
  final courses = parseEvaluationCourses(_fixture('courses'));
  final form = parseQuestionnaire(_fixture('questionnaire'));

  group('学校没配问卷', () {
    test('data 为 null、没有题目都算没配，不当成读错', () {
      expect(() => parseQuestionnaire({'errorCode': 'success', 'data': null}),
          throwsA(isA<EmptyQuestionnaire>()));
      expect(() => parseQuestionnaire({'errorCode': 'success', 'data': {'wjdy': '', 'tmdata': []}}),
          throwsA(isA<EmptyQuestionnaire>()));
      expect(() => parseQuestionnaire({'errorCode': 'success', 'data': {'wjdy': ''}}),
          throwsA(isA<EmptyQuestionnaire>()));
    });
  });

  group('批次', () {
    test('读出名称、起止与打分方式', () {
      expect(batches, hasLength(2));
      expect(fall.name, '2026-2027学年秋季学期期末评教');
      expect(fall.id, 'c1365ab10000WH');
      expect(fall.start, DateTime(2026, 12, 7));
      expect(fall.end, DateTime(2026, 12, 27));
      expect(fall.byIndicator, isTrue);
      expect(fall.distinctRequired, isFalse);
    });

    test('零点截止的那一天整天都算开着', () {
      expect(fall.isOpen(DateTime(2026, 12, 6, 23, 59)), isFalse);
      expect(fall.notStarted(DateTime(2026, 12, 6, 23, 59)), isTrue);
      expect(fall.isOpen(DateTime(2026, 12, 7)), isTrue);
      expect(fall.isOpen(DateTime(2026, 12, 27, 22)), isTrue);
      expect(fall.isOpen(DateTime(2026, 12, 28)), isFalse);
      expect(fall.daysLeft(DateTime(2026, 12, 22, 9)), 5);
      expect(fall.daysLeft(DateTime(2026, 12, 27, 9)), 0);
    });

    test('提醒：剩几天跟着批次，最后三天算紧急', () {
      final reminder = EvaluationReminder(
          round: EvaluationRound(batch: fall, forbidden: false, courses: courses));
      expect(reminder.daysLeft(DateTime(2026, 12, 7, 9)), 20);
      expect(reminder.urgent(DateTime(2026, 12, 24, 9)), isFalse);
      expect(reminder.urgent(DateTime(2026, 12, 25, 9)), isTrue);
      expect(reminder.urgent(DateTime(2026, 12, 27, 9)), isTrue);
    });

    test('rowCount 比取到的多就报错，不当成取全了', () {
      final body = _fixture('batches');
      (body['data'] as Map)['rowCount'] = 5;
      expect(() => parseEvaluationBatches(body), throwsFormatException);
    });

    test('errorCode 不是 success 时带着原话抛 JwRejected', () {
      expect(
        () => jwData({'errorCode': 'pjxt.error', 'errorMessage': '不在网上操作时间范围内'}),
        throwsA(isA<JwRejected>()
            .having((e) => e.message, 'message', '不在网上操作时间范围内')
            .having((e) => e.code, 'code', 'pjxt.error')),
      );
    });
  });

  group('课程', () {
    test('一位教师一行，读出状态与总评分', () {
      expect(courses.map((c) => c.name), ['并行计算', '数据库系统概论', '大学体育（羽毛球）']);
      final [unsaved, saved, submitted] = courses;
      expect((unsaved.saved, unsaved.submitted, unsaved.score), (false, false, null));
      expect((saved.saved, saved.submitted, saved.score), (true, false, '96.5'));
      expect(submitted.submitted, isTrue);
      expect(unsaved.teacher, '张老师');
      expect(unsaved.id, '91942');
    });

    test('课程查询照网页：批次的几个 id 展平在顶层，按 ids 倒序', () {
      expect(coursesQuery(fall, 'C'), {
        'pjgl014id': 'c1365aa20000WH',
        'pjgl009id': '13',
        'pjgl003id': '1',
        'jczy013id': '2026-2027-1',
        'pjgl015id': 'c1365ab10000WH',
        'page': {'pageIndex': 1, 'pageSize': 100, 'orderBy': '[{ "field": "ids", "sortType": "desc"}]', 'conditions': 'C'},
      });
    });

    test('问卷与回显的请求体：行里没有的键不带', () {
      final c = courses.first;
      expect(questionnaireQuery(fall, c), {
        'pjgl015id': 'c1365ab10000WH',
        'jczy013id': '2026-2027-1',
        'kkdwid': '109200',
        'kcdlcode': '1',
        'pjgl004id': 'c1343e9a0000WH',
        'jczy010id': '21017701',
        'sfxszbfs': '1',
        'pjgl011wjid': 'c1343ea30000WH',
      });
      final echo = savedAnswersQuery(fall, c);
      expect(echo, {
        'jczy013id': '2026-2027-1',
        'pjgl009id': '13',
        'pjgl015id': 'c1365ab10000WH',
        'pjgl003id': '1',
        'pjgl018ids': '91942',
        'jczy007ids': '20030081',
        'pjgl021ids': '91942',
      });
      expect(echo.containsKey('jczy012id'), isFalse);
      expect(echo.containsKey('xsgl001id'), isFalse);
    });
  });

  group('问卷', () {
    test('题目按返回顺序，父级题没有题型', () {
      expect(form.questions, hasLength(23));
      expect([for (final q in form.questions) q.raw['tmbh']].sublist(10, 14), ['11', '22', '23', '12']);
      expect(form.questions.where((q) => q.role == QuestionRole.required), hasLength(11));
      final heading = form.questions.singleWhere((q) => q.role == QuestionRole.heading);
      expect(heading.title, '意见和建议');
      expect(heading.kind, isNull);
      final kids = form.questions.where((q) => q.parent == '${heading.id}');
      expect(kids, hasLength(6));
      expect(kids.every((q) => q.kind == QuestionKind.pair && q.role == QuestionRole.optional), isTrue);
      expect(form.fullScore, 100);
      expect(form.intro, contains('匿名'));
    });

    test('只靠 pid 挂着、没有触发选项的子题一直可答', () {
      final answers = defaultAnswers(form);
      expect(form.questions.every((q) => questionActive(form, answers, q)), isTrue);
    });

    test('默认答案：必答题选最高一档，其余留空；合计满分', () {
      final answers = defaultAnswers(form);
      expect(answers.single, hasLength(11));
      for (final q in form.questions.where((q) => q.role == QuestionRole.required)) {
        expect(answers.single[q.key], '${q.id}A');
      }
      expect(answers.text, isEmpty);
      expect(totalScore(form, answers), 100);
      expect(checkAnswers(fall, form, answers), isEmpty);
      expect(defaultBlocker(fall, form), isNull);
    });

    test('改一题后合计跟着变', () {
      final answers = defaultAnswers(form);
      answers.single[form.questions.first.key] = '${form.questions.first.id}C';
      expect(totalScore(form, answers), 97);
    });

    test('必答题没答拦下', () {
      final answers = defaultAnswers(form)..single.remove(form.questions[3].key);
      final problems = checkAnswers(fall, form, answers);
      expect(problems, hasLength(1));
      expect((problems.single as MissingAnswer).question.number, '4');
    });

    test('批次要求选项不全同时，全选「非常满意」拦下，也不给一键好评', () {
      final strict = EvaluationBatch({...fall.raw, 'sfxxbt': '1'});
      expect(checkAnswers(strict, form, defaultAnswers(form)).single, isA<AllSameOption>());
      expect(defaultBlocker(strict, form), isNotNull);
      final mixed = defaultAnswers(form);
      mixed.single[form.questions.first.key] = '${form.questions.first.id}B';
      expect(checkAnswers(strict, form, mixed), isEmpty);
    });
  });

  group('保存的请求体', () {
    test('optionAnswer 照网页 zbCleaning：标题行不推，选答没答推空串，填空没碰不带 bxxms', () {
      final answers = defaultAnswers(form);
      final out = optionAnswers(form, answers);
      expect(out, hasLength(22));
      expect(out.first, {
        'tmlxcode': '1',
        'id': 'c1343ef2000001',
        'xxms': '',
        'answer': 'c1343ef2000001A',
        'zbbh': '1',
      });
      // 选答单选（第 22 题）没答。
      expect(out[11], {'tmlxcode': '1', 'id': 'c1343ef2000022', 'xxms': '', 'answer': '', 'zbbh': '22'});
      // 「意见和建议」那一行不在里面，紧接着是它的第一道子题。
      expect(out.map((e) => e['id']), isNot(contains('c1343ef2000015')));
      expect(out[16], {'tmlxcode': '3', 'id': 'c1343ef2000016', 'xxms': '', 'answer': '', 'zbbh': '16'});
    });

    test('填空两栏都填了就都带，去掉首尾空白', () {
      final answers = defaultAnswers(form)
        ..text['c1343ef2000016'] = ' 讲得清楚 '
        ..second['c1343ef2000016'] = '作业偏多';
      final entry = optionAnswers(form, answers).singleWhere((e) => e['id'] == 'c1343ef2000016');
      expect(entry, {
        'tmlxcode': '3',
        'id': 'c1343ef2000016',
        'xxms': '讲得清楚',
        'bxxms': '作业偏多',
        'answer': '',
        'zbbh': '16',
      });
    });

    test('整个请求体：来处照网页，行里没有的 jczy012id、xsgl001id 不带', () {
      final c = courses.first;
      final body = saveBody(fall, c, form, defaultAnswers(form));
      expect({...body}..remove('optionAnswer'), {
        'pjtype': '1',
        'sfSubmit': '0',
        'jyAnswer': <Object?>[],
        'pjgl010id': 'c13526a90000WH',
        'isdj': false,
        'jczy013id': '2026-2027-1',
        'jczy007ids': '20030081',
        'pjgl003id': '1',
        'pjgl015id': 'c1365ab10000WH',
        'pjgl018ids': '91942',
        'pjgl009id': '13',
        'pjgl021ids': '91942',
        'pjgl014id': 'c1365aa20000WH',
        'sfkzfeq': '0',
        'sfxxbt': '0',
      });
      expect(body['optionAnswer'], hasLength(22));
    });

    test('建议题照网页推空答案，多选型推空数组', () {
      final withJy = Questionnaire({
        ...form.raw,
        'jydata': [
          {'id': 'j1', 'jylxcode': '1'},
          {'id': 'j2', 'jylxcode': '2'},
        ],
      });
      expect(saveBody(fall, courses.first, withJy, defaultAnswers(withJy))['jyAnswer'], [
        {'id': 'j1', 'jylxcode': '1', 'answer': ''},
        {'id': 'j2', 'jylxcode': '2', 'answer': <Object?>[]},
      ]);
    });
  });

  group('子题联动', () {
    // 一道带子题的单选（类别 2），选了「是」才轮到它下面那道必答填空。
    final linked = Questionnaire({
      'tmdata': [
        {
          'id': 'p',
          'tmbh': '1',
          'tmname': '是否有建议',
          'tmlbcode': '2',
          'tmlxcode': '1',
          'options': [
            {'id': 'yes', 'showOption_name': 'A. 是', 'fz': 0},
            {'id': 'no', 'showOption_name': 'B. 否', 'fz': 0},
          ],
        },
        {'id': 'c', 'tmbh': '2', 'tmname': '请写出', 'tmlbcode': '1', 'tmlxcode': '4', 'pid': 'p', 'pjczy01101id': 'yes', 'options': []},
      ],
    });
    final child = linked.questions[1];

    test('父题没选或选了别的，子题不可答、不推、不校验', () {
      final none = EvaluationAnswers();
      expect(questionActive(linked, none, child), isFalse);
      final no = EvaluationAnswers(single: {'p': 'no'});
      expect(questionActive(linked, no, child), isFalse);
      expect(checkAnswers(fall, linked, no), isEmpty);
      expect(optionAnswers(linked, no).map((e) => e['id']), ['p']);
    });

    test('选中触发项后子题可答，没填就拦下', () {
      final yes = EvaluationAnswers(single: {'p': 'yes'});
      expect(questionActive(linked, yes, child), isTrue);
      expect((checkAnswers(fall, linked, yes).single as MissingAnswer).question.key, 'c');
      yes.text['c'] = '多一些案例';
      expect(optionAnswers(linked, yes).last, {'tmlxcode': '4', 'id': 'c', 'xxms': '多一些案例', 'answer': '', 'zbbh': '2'});
    });

    test('必答的不是单选，不能一键好评', () {
      final textRequired = Questionnaire({
        'tmdata': [
          {'id': 't', 'tmbh': '1', 'tmname': '意见', 'tmlbcode': '1', 'tmlxcode': '4', 'options': []},
        ],
      });
      expect(defaultBlocker(fall, textRequired), isNotNull);
    });
  });

  group('回显', () {
    test('未保存时 data 为空，返回 null', () {
      expect(parseSavedAnswers({'errorCode': 'success', 'data': null}, form), isNull);
      expect(parseSavedAnswers({'errorCode': 'success', 'data': <String, Object?>{}}, form), isNull);
    });

    test('单选从 zb/zbval 里读，填空从 dcAnswer 里读', () {
      final saved = parseSavedAnswers({
        'errorCode': 'success',
        'data': {
          'pjzbAnswer': [
            {'zb1': 'c1343ef2000001', 'zbval1': 'c1343ef2000001B', 'zb2': 'c1343ef2000022', 'zbval2': ''},
          ],
          'dcAnswer': [
            {'pjgl011id': 'c1343ef2000016', 'pjgl01101id': null, 'tmname': '很好', 'tmname2': null},
          ],
        },
      }, form)!;
      expect(saved.single, {'c1343ef2000001': 'c1343ef2000001B'});
      expect(saved.text, {'c1343ef2000016': '很好'});
      expect(saved.second, isEmpty);
    });
  });

  group('提交', () {
    test('请求体：每门一项，取行的 ids、教师、课程号', () {
      expect(submitBody(fall, [courses[1]]), {
        'pjgl015id': 'c1365ab10000WH',
        'jczy013id': '2026-2027-1',
        'list': [
          {'pjgl018id': '91941', 'jczy007id': '20030082', 'jczy010id': '21017702'},
        ],
      });
      expect(windowQuery(fall), {'jczy013id': '2026-2027-1'});
    });

    test('时间检查回空数组或空就是不在时间内', () {
      expect(parseWindowOpen({'errorCode': 'success', 'data': <Object?>[]}), isFalse);
      expect(parseWindowOpen({'errorCode': 'success', 'data': null}), isFalse);
      expect(parseWindowOpen({'errorCode': 'success', 'data': [{'id': 1}]}), isTrue);
    });
  });

  group('成绩与评教', () {
    test('能看全部成绩时不带 kthList', () {
      final withheld = withheldClasses({'errorCode': 'success', 'data': {'sfckcjcode': '1'}});
      expect(withheld, isNull);
      expect(transcriptQuery('C', withheld: withheld).containsKey('kthList'), isFalse);
    });

    test('没评教时把 kthList 原样放进成绩查询的顶层', () {
      final withheld = withheldClasses({
        'errorCode': 'success',
        'data': {'sfckcjcode': '0', 'kthList': ['2026-2027-1-21017701-01', '2026-2027-1-21017702-01']},
      });
      expect(withheld, hasLength(2));
      final query = transcriptQuery('C', withheld: withheld);
      expect(query['kthList'], ['2026-2027-1-21017701-01', '2026-2027-1-21017702-01']);
      expect(query['cjckflag'], 'xsdcjck');
      expect((query['page'] as Map)['conditions'], 'C');
    });

    test('说不能全看却没给 kthList，报错而不是当成全能看', () {
      expect(() => withheldClasses({'errorCode': 'success', 'data': {'sfckcjcode': '0'}}), throwsFormatException);
    });

    test('成绩单记下被藏起的门数', () {
      final transcript = parseTranscript({'errorCode': 'success', 'data': <Object?>[]}, withheld: 3);
      expect(transcript.terms, isEmpty);
      expect(transcript.withheld, 3);
    });
  });
}
