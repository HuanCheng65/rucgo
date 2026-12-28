import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/courses/grades_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/fills.dart';

/// 样本第一行是 2026-11-28 取下的真实返回（已脱敏，通过制）；后两行照它的字段编了
/// 一门百分制、一门没及格的，守住分制与及格的读法。
Map<String, dynamic> _fixture() => asJsonObject(
    File('test/fixtures/graduate_grades.json').readAsStringSync());

Map<String, dynamic> _undergrad() => asJsonObject(
    File('test/fixtures/undergraduate_grades.json').readAsStringSync());

/// 账号记录里只有一个身份，层次由测试给。
/// 只记在内存里的设置存储，看「看过的」游标写没写。
class _Prefs implements SharedPreferencesWithCache {
  final values = <String, Object>{};

  @override
  String? getString(String key) => values[key] as String?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('成绩页不该用到 ${invocation.memberName}');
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
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('成绩页不该用到 ${invocation.memberName}');
}

class _Undergraduate implements UndergraduateRepository {
  @override
  Future<UndergradTranscript> transcript() async => parseTranscript(_undergrad(),
      componentNames: const {'1': '平时成绩', '2': '期中成绩', '3': '期末成绩'});

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('成绩页不该用到 ${invocation.memberName}');
}

class _Graduate implements GraduateRepository {
  @override
  Future<List<(Term, List<Grade>)>> grades() async {
    if (hold case final hold?) await hold.future;
    return parseGrades(_fixture());
  }

  Completer<void>? hold;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('成绩页不该用到 ${invocation.memberName}');
}

void main() {
  test('全是通过制的学期没有绩点，有计绩点课的 0.00 照写', () {
    UndergradTerm term(String gpa, num graded) => UndergradTerm(
        name: '', earnedCredits: 2, gpa: gpa, gradedCredits: graded, gradedPoints: 0, courses: const []);
    expect(term('0.00', 0).shownGpa, isNull);
    expect(term('', 0).shownGpa, isNull);
    expect(term('0.00', 3).shownGpa, '0.00');
    expect(term('3.70', 3).shownGpa, '3.70');
  });

  group('解析', () {
    test('按学期分组，新学期在前', () {
      final terms = parseGrades(_fixture());

      expect(terms.map((t) => t.$1.code), ['20261', '20252']);
      expect(terms.last.$2.map((g) => g.course), ['分布式系统', '机器学习']);
    });

    test('成绩取网页显示的那一列：通过制是 P，不是内部码', () {
      final pass = parseGrades(_fixture()).first.$2.single;

      expect(pass.score, 'P');
      expect(pass.scale, '通过制');
      expect(pass.credits, 3);
      expect(pass.passed, isTrue);
    });

    test('总条数对不上就抛，不悄悄只显示一部分', () {
      final body = _fixture();
      (body['datas'] as Map)['xscjcx']['totalSize'] = 1000;

      expect(() => parseGrades(body), throwsFormatException);
    });
  });

  group('本科成绩', () {
    test('课接在学期汇总前面，按学期收拢，新学期在前', () {
      final transcript = parseTranscript(_undergrad());

      expect(transcript.terms.map((t) => t.name),
          ['2022-2023学年春季学期', '2022-2023学年秋季学期']);
      expect(transcript.terms.last.courses.first.name, '太极拳');
      expect(transcript.terms.last.courses.first.score, 'P');
    });

    test('总绩点照网页的算法：各学期合起来除，三位有效数字', () {
      final transcript = parseTranscript(_undergrad());
      final credits = transcript.terms.fold<num>(0, (s, t) => s + t.gradedCredits);
      final points = transcript.terms.fold<num>(0, (s, t) => s + t.gradedPoints);

      expect(transcript.gpa,
          double.parse((points / credits * 1000).toStringAsPrecision(3)) / 1000);
    });

    test('最后一学期没有汇总行就抛', () {
      final body = _undergrad();
      (body['data'] as List).removeLast();

      expect(() => parseTranscript(body), throwsFormatException);
    });
  });

  group('身份', () {
    test('当前身份与主属组织', () {
      final (list, current) = parseIdentities({
        'multiAccounts': [
          {'code': '2026000000', 'name': '某某', 'onLine': true, 'category': '学生', 'isAlumni': false,
            'org': [{'code': '101700', 'name': '信息学院', 'isMain': true}]},
          {'code': '2022000000', 'name': '某某', 'onLine': false, 'category': '校友', 'isAlumni': true,
            'org': [{'code': '101700', 'name': '信息学院', 'isMain': false}]},
        ],
      });

      expect(current, '2026000000');
      expect(list.map((i) => (i.category, i.orgCode)),
          [('学生', '101700'), ('校友', '101700')]);
    });

    test('培养层次只认见过的写法，还不知道的是 null', () {
      const base = Identity(code: '0', name: '', category: '学生', alumni: false,
          orgCode: '', orgName: '');

      expect(base.withLevel('本科').level, StudyLevel.undergraduate);
      expect(base.withLevel('硕士').level, StudyLevel.graduate);
      expect(base.withLevel('专科').level, StudyLevel.other);
      expect(base.level, isNull);
    });
  });

  late _Prefs prefs;
  late _Graduate graduate;

  Future<void> show(WidgetTester tester, String level) async {
    prefs = _Prefs();
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        portalRepositoryProvider.overrideWithValue(_Portal(level)),
        graduateRepositoryProvider.overrideWithValue(graduate = _Graduate()),
        undergraduateRepositoryProvider.overrideWithValue(_Undergraduate()),
        preferencesProvider.overrideWithValue(prefs),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        builder: fillsHost,
      locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const GradesPage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('研究生身份：研究生系统的成绩，学期、学分、分数', (tester) async {
    await show(tester, '硕士');

    expect(find.text('2026-2027学年 第一学期'), findsOneWidget);
    expect(find.text('P'), findsOneWidget);
    expect(find.text('92'), findsOneWidget);
    // 没及格的那门不算进学期学分。
    expect(find.text('2 学分'), findsOneWidget);
    // 打开成绩页就算看过了：「看过的」游标记下了每门课，不含分数原文。
    final seen = prefs.values['watch.grades.seen']! as String;
    expect(seen, isNot(contains('92')));
    expect(seen, contains('|'));
  });

  testWidgets('本科身份：本科教务的成绩，顶上是总绩点', (tester) async {
    await show(tester, '本科');
    final transcript = parseTranscript(_undergrad());

    expect(find.text('平均学分绩点'), findsOneWidget);
    expect(find.text(transcript.gpa!.toStringAsFixed(2)), findsOneWidget);
    expect(find.text('2022-2023学年秋季学期'), findsOneWidget);

    // 点一门课展开：教师、开课单位、分项成绩。
    await tester.ensureVisible(find.text('高等代数Ⅰ'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('高等代数Ⅰ'));
    await tester.pumpAndSettle();
    expect(find.text('数学学院'), findsOneWidget);
    expect(find.text('平时成绩'), findsOneWidget);
    expect(find.text('期末成绩'), findsOneWidget);
  });

  testWidgets('应用能往每门课里放东西', (tester) async {
    await installFills(tester);
    await show(tester, '硕士');
    await expectFills(tester, 'grades');
  });

  testWidgets('下拉刷新等到真正取完', (tester) async {
    await show(tester, '硕士');
    final hold = graduate.hold = Completer<void>();
    await tester.fling(find.byType(CustomScrollView), const Offset(0, 400), 1000);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    hold.complete();
    await tester.pumpAndSettle();
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });
}
