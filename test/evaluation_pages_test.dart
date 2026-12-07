import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/courses/evaluation_page.dart';
import 'package:rucgo/ui/courses/grades_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/evaluation_$name.json').readAsStringSync());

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
          EvaluationAnswers answers) async =>
      saved.add(saveBody(batch, course, form, answers));

  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) async {
    windowChecks++;
    return true;
  }

  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async =>
      submitted.add(submitBody(batch, courses));

  @override
  Future<UndergradTranscript> transcript() async =>
      UndergradTranscript(const [], withheld: withheld);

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
  Future<void> show(WidgetTester tester, _Jw jw, Widget home) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        undergraduateRepositoryProvider.overrideWithValue(jw),
        portalRepositoryProvider.overrideWithValue(_Portal('本科')),
        preferencesProvider.overrideWithValue(_Prefs()),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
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

    await tester.tap(find.text('全部好评并保存（1 门）'));
    await tester.pumpAndSettle();

    expect(jw.saved, hasLength(1));
    expect(jw.saved.single['pjgl018ids'], '91942');
    final answers = (jw.saved.single['optionAnswer'] as List).cast<Map>();
    expect(answers.where((a) => '${a['answer']}'.endsWith('A')), hasLength(11));
    expect(find.text('已保存 1 门'), findsOneWidget);
  });

  testWidgets('全部好评并保存：学校没配问卷的那门单独说明，其余照常保存', (tester) async {
    final jw = _Jw(emptyCourse: true);
    await show(tester, jw, const EvaluationPage());

    await tester.tap(find.text('全部好评并保存（2 门）'));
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

  test('研究生身份不提醒评教，也不去问教务', () async {
    final container = ProviderContainer(overrides: [
      portalRepositoryProvider.overrideWithValue(_Portal('硕士')),
      undergraduateRepositoryProvider.overrideWithValue(_NoCalls()),
    ]);
    addTearDown(container.dispose);
    expect(await container.read(evaluationReminderProvider.future), isNull);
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
}

class _NoCalls implements UndergraduateRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('研究生不该去问教务：${invocation.memberName}');
}
