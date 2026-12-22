import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/evaluation.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/json.dart';

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/graduate_evaluation_$name.json').readAsStringSync());

/// 研究生系统的替身：记下写请求，答案存在内存里。
class _Sessions implements SessionManager {
  /// 教师工号 → 存着的答案明细。
  final stored = <String, List<Object?>>{};
  final writes = <Map<String, String>>[];
  final requests = <String>[];

  /// 第几次写要被拒绝（从 1 数）。
  int? refuseAt;

  @override
  Future<Response<dynamic>> postForm(RemoteSystem system, Uri url, Map<String, String> fields) async {
    expect(system, graduateEvaluationSystem);
    final name = url.pathSegments.last;
    requests.add(name);
    final Object body = switch (name) {
      'xskcpjwjcx.do' => _fixture('courses'),
      'loadWjxx.do' => _fixture('questionnaire'),
      'loadPjjgmxxx.do' => {'pjjgmxList': stored[fields['BPRID']] ?? const []},
      'pjjgxg.do' => _write(fields),
      _ => throw StateError('不该请求 $url'),
    };
    return Response(requestOptions: RequestOptions(path: '$url'), data: body, statusCode: 200);
  }

  Map<String, Object?> _write(Map<String, String> fields) {
    writes.add(fields);
    if (writes.length == refuseAt) {
      return {'code': '0', 'datas': {'pjjgxg': {'code': -1, 'msg': '不在评教时间内'}}};
    }
    stored[fields['BPRID']!] = [
      for (final a in (jsonDecode(fields['PJJGMXJSON']!) as List).cast<Map<String, dynamic>>())
        if (a.containsKey('DF') || a.containsKey('TXNR'))
          {'WJNRWID': a['WJNRWID'], 'LX': a.containsKey('DF') ? 1 : 3, 'DF': num.tryParse('${a['DF']}'), 'TXNR': a['TXNR']},
    ];
    return {'code': '0', 'datas': {'pjjgxg': {'code': 1, 'msg': ''}}};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _NoCache implements JsonCache {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('评教不落这里的缓存');
}

void main() {
  final rows = parseEvaluationRows(_fixture('courses'));
  final batch = batchesOf(rows).single;
  final courses = coursesOf(rows, batch);
  final form = parseGsappQuestionnaire(_fixture('questionnaire'));

  group('列表', () {
    test('批次由课程行归并；截止日期那一整天都算开着', () {
      expect(batch.name, '2026—2027学年秋季学期研究生课程评教');
      expect(batch.isOpen(DateTime(2026, 12, 21, 23)), isFalse);
      expect(batch.isOpen(DateTime(2026, 12, 22)), isTrue);
      expect(batch.isOpen(DateTime(2027, 3, 1, 23, 59)), isTrue);
      expect(batch.isOpen(DateTime(2027, 3, 2)), isFalse);
    });

    test('同一个班两位教师各算一门', () {
      expect(courses.map((c) => c.teacher), ['张三', '李四', '王五', '赵六']);
      expect(courses.toSet(), hasLength(4));
      expect(courses.map((c) => c.submitted), [false, false, false, true]);
    });

    test('没取全就报错', () {
      final body = _fixture('courses');
      ((body['datas'] as Map)['xskcpjwjcx'] as Map)['totalSize'] = 9;
      expect(() => parseEvaluationRows(body), throwsFormatException);
    });

    test('快照存取后还是研究生系统的批次与课程', () {
      Object? json(Object? v) => jsonDecode(jsonEncode(v));
      final b = evaluationBatchesCodec.decode(json(evaluationBatchesCodec.encode([batch]))).single;
      expect((b.system, b), (EvaluationSystem.graduate, batch));
      final drafted = withDraft(batch, courses.first, form, defaultAnswers(form));
      final c = evaluationRoundCodec.decode(json(evaluationRoundCodec.encode((false, [drafted])))).$2.single;
      expect((c.saved, c.score, c.teacher), (true, '100', '张三'));
    });
  });

  group('问卷', () {
    test('题号、中英文拆开；15 道必答单选、3 道选答填空，满分 100', () {
      expect(form.questions, hasLength(20));
      final first = form.questions[1];
      expect((first.number, first.title), ('1', '老师为人师表，言行规范，自觉以德立身、立学、施教。'));
      expect(first.titleEn, startsWith('The instructor behaves professionally'));
      expect([for (final q in form.questions) if (q.role == QuestionRole.required) q.number],
          [for (var i = 1; i <= 15; i++) '$i']);
      expect(form.questions.every((q) => q.titleEn != null), isTrue);
      expect(form.questions[16].title, '二、开放题');
      expect(form.questions.first.title, '一、选择题（从1分-5分分别对应非常不赞同、不赞同、一般、赞同、非常赞同）');
      expect(form.questions.last.maxLength, 1000);
      expect(form.fullScore, 100);
    });

    test('5 分制与 10 分制的同一档叫法相同', () {
      final five = form.questions[1], ten = form.questions[7];
      expect(five.options.map((o) => o.label), ['1分', '2分', '3分', '4分', '5分']);
      expect(ten.options.map((o) => o.label), ['2分', '4分', '6分', '8分', '10分']);
      expect(five.options.map((o) => o.level), ten.options.map((o) => o.level));
      expect(ten.best!.level, '非常赞同');
    });

    test('没有题目时是 EmptyQuestionnaire', () {
      expect(() => parseGsappQuestionnaire({..._fixture('questionnaire'), 'wjnrList': []}),
          throwsA(isA<EmptyQuestionnaire>()));
    });

    test('网页不画的题型不猜', () {
      final body = _fixture('questionnaire');
      ((body['wjnrList'] as List)[1] as Map)['LX'] = 2;
      expect(() => parseGsappQuestionnaire(body), throwsFormatException);
    });
  });

  test('请求体照网页：标题行占一条，分值是字符串，没答是空串', () {
    final answers = defaultAnswers(form)..text[form.questions.last.key] = ' 无 ';
    answers.single.remove(form.questions[1].key);
    final fields = writeFields(courses[1], form, answers, submit: false);
    expect(fields.keys, [
      'XNXQDM', 'BJDM', 'PCWID', 'WJWID', 'BPRID', 'BPRXM', 'KCDM', 'KCMC', 'BJMC', 'KKDW', 'ZTDM', 'ZF', 'PJJGMXJSON',
    ]);
    expect((fields['BPRID'], fields['BPRXM'], fields['ZTDM'], fields['ZF']), ('20990002', '李四', '0', '0'));
    final sent = jsonDecode(fields['PJJGMXJSON']!) as List;
    expect(sent, hasLength(20));
    expect(sent[0], {'WJNRWID': form.questions[0].id, 'SFHZDF': 0});
    expect(sent[1], {'WJNRWID': form.questions[1].id, 'SFHZDF': 1, 'DF': ''});
    expect(sent[2], {'WJNRWID': form.questions[2].id, 'SFHZDF': 1, 'DF': '5'});
    expect(sent[7]['DF'], '10');
    expect(sent.last, {'WJNRWID': form.questions.last.id, 'SFHZDF': 0, 'TXNR': '无'});
    expect(writeFields(courses[1], form, answers, submit: true)['ZTDM'], '99');
  });

  group('仓库', () {
    late _Sessions sessions;
    late GraduateRepository repo;
    setUp(() {
      sessions = _Sessions();
      repo = GraduateRepository(sessions, _NoCache(), tintSlots: 8);
    });

    test('保存后列表里是已保存，带总分；问卷只取一次', () async {
      await repo.saveEvaluation(batch, courses.first, form, defaultAnswers(form));
      sessions.requests.clear();
      final after = await repo.evaluationCourses(batch);
      expect(after.map((c) => c.saved), [true, false, false, false]);
      expect(after.first.score, '100');
      expect(sessions.requests.where((r) => r == 'loadWjxx.do'), hasLength(1));
      final (_, answers) = await repo.evaluationForm(batch, courses.first);
      expect(answers!.single, defaultAnswers(form).single);
    });

    test('在网页上只填了一半的仍算未评，答案读得回来', () async {
      sessions.stored['20990001'] = [
        {'WJNRWID': form.questions[1].id, 'LX': 1, 'DF': 3},
        {'WJNRWID': form.questions.last.id, 'LX': 3, 'TXNR': '挺好'},
      ];
      expect((await repo.evaluationCourses(batch)).first.saved, isFalse);
      final (_, draft) = await repo.evaluationForm(batch, courses.first);
      final filled = draft!.over(defaultAnswers(form));
      expect(checkAnswers(batch, form, filled), isEmpty);
      expect((totalScore(form, filled), filled.text.values.single), (98, '挺好'));
    });

    test('提交：逐门重读暂存的答案，原样以 99 发出', () async {
      final answers = defaultAnswers(form)..text[form.questions.last.key] = '无';
      await repo.saveEvaluation(batch, courses.first, form, answers);
      await repo.submitEvaluations(batch, [courses.first]);
      final [draft, submit] = sessions.writes;
      expect(submit, {...draft, 'ZTDM': '99'});
    });

    test('没有暂存答案的不提交', () async {
      await expectLater(repo.submitEvaluations(batch, [courses.first]), throwsStateError);
      expect(sessions.writes, isEmpty);
    });

    test('中途失败时说明前面几门已经提交，后面的不再发', () async {
      for (final c in courses.take(3)) {
        await repo.saveEvaluation(batch, c, form, defaultAnswers(form));
      }
      sessions
        ..writes.clear()
        ..refuseAt = 2;
      final error = await repo.submitEvaluations(batch, courses.take(3).toList()).then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<EvaluationSubmitStopped>());
      expect((error! as EvaluationSubmitStopped).submitted.single.teacher, '张三');
      expect(sessions.writes, hasLength(2));
      expect(describeFailure(error), '已提交 网络与通信；中国式现代化的理论与实践 提交失败：研究生系统拒绝了请求：不在评教时间内');
    });
  });
}
