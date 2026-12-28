import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/motion_kit.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/systems/graduate/evaluation.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/courses/evaluation_page.dart';
import 'package:rucgo/ui/courses/grades_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

Map<String, dynamic> _fixture(String name, [String kind = 'evaluation']) =>
    asJsonObject(File('test/fixtures/${kind}_$name.json').readAsStringSync());

String _stamp(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} 00:00:00';

/// 教务的替身：秋季批次挪到「此刻开着、还剩五天」，记下保存与提交，不联网。
class _Jw implements UndergraduateRepository {
  _Jw({this.withheld = 0, this.emptyCourse = false});

  final int withheld;

  /// 多一门学校没配问卷的课（问卷 data 为 null），像卢卫老师那门荣誉课。
  final bool emptyCourse;
  final saved = <Map<String, Object?>>[];
  final submitted = <Map<String, Object?>>[];
  var windowChecks = 0;

  @override
  Future<List<EvaluationBatch>> evaluationBatches() async {
    final body = _fixture('batches');
    final rows = ((body['data'] as Map)['items'] as List).cast<Map<String, dynamic>>();
    final today = DateTime.now();
    rows.first
      ..['kssj'] = _stamp(today.subtract(const Duration(days: 15)))
      ..['jssj'] = _stamp(today.add(const Duration(days: 5)));
    return parseEvaluationBatches(body);
  }

  @override
  Future<bool> evaluationForbidden(EvaluationBatch batch) async => false;

  @override
  Future<List<EvaluationCourse>> evaluationCourses(EvaluationBatch batch) async {
    final body = _fixture('courses');
    if (emptyCourse) {
      final data = body['data'] as Map<String, dynamic>;
      final rows = (data['items'] as List).cast<Map<String, dynamic>>();
      rows.add({...rows.first, 'ids': '91999', 'kc_name': '数据库系统概论荣誉课程', 'teacher_name': '卢卫'});
      data['rowCount'] = rows.length;
    }
    return parseEvaluationCourses(body);
  }

  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) async =>
      '${course.id}' == '91999'
          ? (parseQuestionnaire({'errorCode': 'success', 'data': null}), null)
          : (parseQuestionnaire(_fixture('questionnaire')), null);

  @override
  Future<void> saveEvaluation(EvaluationBatch batch, EvaluationCourse course, Questionnaire form,
          EvaluationAnswers answers) async {
    _expire('save');
    saved.add(saveBody(batch, course, form, answers));
  }

  /// 登录页的替身，与要在哪一步过期一次。
  final signIn = SignInDone();
  String? expireAt;

  void _expire(String step) {
    if (expireAt != step) return;
    expireAt = null;
    signIn.expect = true;
    throw SessionExpired(undergraduateSystem, Uri(), Uri());
  }

  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) async {
    windowChecks++;
    return true;
  }

  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async {
    _expire('submit');
    submitted.add(submitBody(batch, courses));
  }

  @override
  Future<UndergradTranscript> transcript() async =>
      UndergradTranscript(const [], withheld: withheld);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('评教页不该用到 ${invocation.memberName}');
}

/// 研究生系统的替身：批次挪到「此刻开着、还剩五天」，保存过的回到列表里，不联网。
class _Yjs implements GraduateRepository {
  final saved = <Map<String, String>>[];
  final submitted = <String>[];
  final _answers = <Object?, EvaluationAnswers>{};

  List<Map<String, dynamic>> get _rows {
    final rows = parseEvaluationRows(_fixture('courses', 'graduate_evaluation'));
    final today = DateTime.now();
    for (final row in rows) {
      row['PJKSRQ'] = _stamp(today.subtract(const Duration(days: 1))).split(' ').first;
      row['PJJSRQ'] = _stamp(today.add(const Duration(days: 5))).split(' ').first;
      if (submitted.contains(row['RKJSXM'])) row['SFWCPJ'] = 1;
    }
    return rows;
  }

  Questionnaire get _form => parseGsappQuestionnaire(_fixture('questionnaire', 'graduate_evaluation'));

  @override
  Future<List<EvaluationBatch>> evaluationBatches() async => batchesOf(_rows);

  @override
  Future<bool> evaluationForbidden(EvaluationBatch batch) async => false;

  @override
  Future<List<EvaluationCourse>> evaluationCourses(EvaluationBatch batch) async =>
      [for (final c in coursesOf(_rows, batch)) withDraft(batch, c, _form, _answers[c.id])];

  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) async =>
      (_form, _answers[course.id]);

  @override
  Future<void> saveEvaluation(
      EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers) async {
    saved.add(writeFields(course, form, answers, submit: false));
    _answers[course.id] = answers;
  }

  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) async => true;

  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async =>
      submitted.addAll([for (final c in courses) c.teacher]);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('评教页不该用到 ${invocation.memberName}');
}

class _Portal implements PortalRepository {
  _Portal(this.level);

  final String level;

  @override
  Future<Account> account() async => Account(
        identities: [
          Identity(
              code: '0000000000', name: '某某', category: '学生', alumni: false,
              orgCode: '101700', orgName: '信息学院', levelText: level),
        ],
        currentCode: '0000000000',
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _Prefs implements SharedPreferencesWithCache {
  @override
  String? getString(String key) => null;

  @override
  Future<void> setString(String key, String value) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  Future<void> show(WidgetTester tester, UndergraduateRepository jw, Widget home, {GraduateRepository? graduate}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        undergraduateRepositoryProvider.overrideWithValue(jw),
        portalRepositoryProvider.overrideWithValue(_Portal(graduate == null ? '本科' : '硕士')),
        if (graduate != null) graduateRepositoryProvider.overrideWithValue(graduate),
        preferencesProvider.overrideWithValue(_Prefs()),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        navigatorObservers: [if (jw is _Jw) jw.signIn],
        home: home,
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('列表：还剩几天、几门没提交，按状态分组', (tester) async {
    await show(tester, _Jw(), const EvaluationPage());

    expect(find.text('2026-2027学年秋季学期期末评教'), findsWidgets);
    expect(find.text('还剩 5 天'), findsOneWidget);
    expect(find.textContaining('门未提交', findRichText: true), findsOneWidget);
    expect(find.text('已保存'), findsOneWidget);
    expect(find.text('未评'), findsOneWidget);
    await tester.ensureVisible(find.text('已提交'));
    expect(find.text('已提交'), findsOneWidget);
  });

  testWidgets('全部好评并保存：只保存未评的，按默认答案', (tester) async {
    final jw = _Jw();
    await show(tester, jw, const EvaluationPage());

    await tester.tap(find.text('其余全部好评并保存（1 门）'));
    await tester.pumpAndSettle();

    expect(jw.saved, hasLength(1));
    expect(jw.saved.single['pjgl018ids'], '91942');
    final answers = (jw.saved.single['optionAnswer'] as List).cast<Map>();
    expect(answers.where((a) => '${a['answer']}'.endsWith('A')), hasLength(11));
    expect(find.text('已保存 1 门'), findsOneWidget);
  });

  for (final reduce in [false, true]) {
    testWidgets('保存后「未评」那一组${reduce ? '直接收走（减少动态效果）' : '收起，途中还看得见'}', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduce);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await show(tester, _Jw(), const EvaluationPage(), graduate: _Yjs());
      final button = find.textContaining('全部好评并保存');
      double height() => button.evaluate().isEmpty
          ? 0
          : tester.getSize(find.ancestor(of: button, matching: find.byType(RucMaybe)).first).height;
      final full = height();
      await tester.tap(button);
      final seen = <double>{};
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        seen.add(height());
      }
      expect(seen.any((h) => h > 0 && h < full), !reduce);
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      expect(find.text('未评'), findsNothing);
    });
  }

  testWidgets('全部好评并保存：学校没配问卷的那门单独说明，其余照常保存', (tester) async {
    final jw = _Jw(emptyCourse: true);
    await show(tester, jw, const EvaluationPage());

    await tester.tap(find.text('其余全部好评并保存（2 门）'));
    await tester.pumpAndSettle();

    expect(jw.saved.single['pjgl018ids'], '91942');
    expect(find.text('已保存 1 门'), findsOneWidget);
    expect(find.text('以下课程暂无评价问卷，学校配置后即可评价：数据库系统概论荣誉课程。'), findsOneWidget);
    expect(find.textContaining('FormatException'), findsNothing);
  });

  testWidgets('表单：学校没配问卷时说明原因，不显示报错', (tester) async {
    await show(tester, _Jw(emptyCourse: true), const EvaluationPage());

    await tester.ensureVisible(find.text('数据库系统概论荣誉课程'));
    await tester.tap(find.text('数据库系统概论荣誉课程'));
    await tester.pumpAndSettle();
    expect(find.text('本课程暂无评价问卷'), findsOneWidget);
    expect(find.text('学校尚未配置本课程的问卷题目，配置后即可评价。'), findsOneWidget);
    expect(find.text('保存'), findsNothing);
  });

  testWidgets('提交：勾选已保存的，先查时间，再确认，确认后才发', (tester) async {
    final jw = _Jw();
    await show(tester, jw, const EvaluationPage());

    // 已保存的默认勾上；取消了就说要先选，按钮按不动。
    await tester.tap(find.bySemanticsLabel('选择「数据库系统概论」'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('请选择要提交的课程'));
    await tester.pumpAndSettle();
    expect(jw.windowChecks, 0);
    await tester.tap(find.bySemanticsLabel('选择「数据库系统概论」'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交 1 门'));
    await tester.pumpAndSettle();

    expect(jw.windowChecks, 1);
    expect(find.text('将提交 1 门课的评价。提交后不能修改。'), findsOneWidget);
    expect(jw.submitted, isEmpty);

    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();
    expect(jw.submitted.single['list'], [
      {'pjgl018id': '91941', 'jczy007id': '20030082', 'jczy010id': '21017702'},
    ]);
  });

  testWidgets('表单：必答题预选「非常满意」，合计 100，保存后回到列表', (tester) async {
    final jw = _Jw();
    await show(tester, jw, const EvaluationPage());

    await tester.tap(find.text('并行计算'));
    await tester.pumpAndSettle();
    expect(find.text('100'), findsOneWidget);
    expect(find.text('问卷导言'), findsOneWidget);

    // 第一题改成「C. 一般」：合计少 3 分。
    await tester.tap(find.text('C. 一般').first);
    await tester.pumpAndSettle();
    expect(find.text('97'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(jw.saved, hasLength(1));
    expect((jw.saved.single['optionAnswer'] as List).first['answer'], 'c1343ef2000001C');
    expect(find.text('已保存「并行计算」'), findsOneWidget);
  });

  testWidgets('成绩页：有课没评教时提示几门，点了去评教', (tester) async {
    await show(tester, _Jw(withheld: 2), const GradesPage());

    expect(find.text('2 门课评教后才能查看成绩'), findsOneWidget);
    await tester.tap(find.text('去评教'));
    await tester.pumpAndSettle();
    expect(find.byType(EvaluationPage), findsOneWidget);
  });

  test('不是学生的身份不提醒评教，也不去问学校系统', () async {
    final container = ProviderContainer(overrides: [
      portalRepositoryProvider.overrideWithValue(_Portal('')),
      undergraduateRepositoryProvider.overrideWithValue(_NoCalls()),
      graduateRepositoryProvider.overrideWithValue(_Yjs()),
    ]);
    addTearDown(container.dispose);
    expect(await container.read(evaluationReminderProvider.future), isNull);
  });

  test('研究生身份从研究生系统提醒，不去问教务', () async {
    final container = ProviderContainer(overrides: [
      portalRepositoryProvider.overrideWithValue(_Portal('硕士')),
      undergraduateRepositoryProvider.overrideWithValue(_NoCalls()),
      graduateRepositoryProvider.overrideWithValue(_Yjs()),
    ]);
    addTearDown(container.dispose);
    final reminder = await container.read(evaluationReminderProvider.future);
    expect(reminder!.pending.map((c) => c.teacher), ['张三', '李四', '王五']);
  });

  testWidgets('研究生：全部好评后各门 100 分，默认全选，逐门发出', (tester) async {
    final yjs = _Yjs();
    await show(tester, _NoCalls(), const EvaluationPage(), graduate: yjs);

    expect(find.text('还剩 5 天'), findsOneWidget);
    await tester.tap(find.text('其余全部好评并保存（3 门）'));
    await tester.pumpAndSettle();
    expect(yjs.saved.map((f) => f['ZTDM']), ['0', '0', '0']);
    expect(find.text('100'), findsNWidgets(3));

    // 等「已保存 3 门」的提示收走，它压着底部的按钮。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交 3 门'));
    await tester.pumpAndSettle();
    expect(yjs.submitted, isEmpty);
    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();
    expect(yjs.submitted, ['张三', '李四', '王五']);
    expect(find.text('已提交 3 门'), findsOneWidget);
  });

  testWidgets('研究生：问卷只显示中文题目，改一题后合计跟着变', (tester) async {
    final yjs = _Yjs();
    await show(tester, _NoCalls(), const EvaluationPage(), graduate: yjs);

    await tester.tap(find.text('网络与通信'));
    await tester.pumpAndSettle();
    expect(find.textContaining('老师为人师表', findRichText: true), findsOneWidget);
    expect(find.textContaining('instructor', findRichText: true), findsNothing);
    expect(find.text('100'), findsOneWidget);
    await tester.tap(find.text('3分').first);
    await tester.pumpAndSettle();
    expect(find.text('98'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('已保存「网络与通信」'), findsOneWidget);
  });

  test('本科身份、批次开着、有没提交的课时提醒', () async {
    final container = ProviderContainer(overrides: [
      portalRepositoryProvider.overrideWithValue(_Portal('本科')),
      undergraduateRepositoryProvider.overrideWithValue(_Jw()),
    ]);
    addTearDown(container.dispose);
    final reminder = await container.read(evaluationReminderProvider.future);
    expect(reminder!.pending.map((c) => c.name), ['并行计算', '数据库系统概论']);
  });

  testWidgets('全部好评并保存：自己改过没保存的留着，只补没答的', (tester) async {
    final jw = _Jw();
    await show(tester, jw, const EvaluationPage());
    await tester.tap(find.text('并行计算'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('C. 一般').first);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('保存'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('其余全部好评并保存（1 门）'));
    await tester.pumpAndSettle();
    final answers = (jw.saved.single['optionAnswer'] as List).cast<Map>();
    expect(answers.first['answer'], 'c1343ef2000001C');
    expect(answers.where((a) => '${a['answer']}'.endsWith('A')), hasLength(10));
  });

  testWidgets('提交：存过之后又改了没保存的，确认时说明', (tester) async {
    final jw = _Jw();
    await show(tester, jw, const EvaluationPage());
    await tester.tap(find.text('数据库系统概论'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('C. 一般').first);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('保存'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交 1 门'));
    await tester.pumpAndSettle();
    expect(find.textContaining('数据库系统概论有未保存的修改，本次按已保存的内容提交。'), findsOneWidget);
  });

  testWidgets('确认提交后登录过期：登录回来接着交，不再问一遍', (tester) async {
    final jw = _Jw()..expireAt = 'submit';
    await show(tester, jw, const EvaluationPage());
    await tester.tap(find.text('提交 1 门'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();
    expect(jw.signIn.count, 1);
    expect(jw.submitted, hasLength(1));
    expect(find.text('提交评教'), findsNothing);
    expect(find.text('已提交 1 门'), findsOneWidget);
  });

  testWidgets('保存时登录过期：表单与一键保存都接着存完', (tester) async {
    final jw = _Jw()..expireAt = 'save';
    await show(tester, jw, const EvaluationPage());
    await tester.tap(find.text('其余全部好评并保存（1 门）'));
    await tester.pumpAndSettle();
    expect(jw.signIn.count, 1);
    expect(jw.saved, hasLength(1));

    // 等「已保存 1 门」的提示收走，它压着底部的按钮。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    jw.expireAt = 'save';
    await tester.tap(find.text('并行计算'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(jw.signIn.count, 2);
    expect(jw.saved, hasLength(2));
    expect(find.text('已保存「并行计算」'), findsOneWidget);
  });
}

class _NoCalls implements UndergraduateRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该去问教务：${invocation.memberName}');
}
