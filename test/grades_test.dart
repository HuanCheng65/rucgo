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
import 'package:rucgo/ui/courses/courses_page.dart';
import 'package:rucgo/ui/services/capabilities.dart';

/// 样本第一行是 2026-11-28 取下的真实返回（已脱敏，通过制）；后两行照它的字段编了
/// 一门百分制、一门没及格的，守住分制与及格的读法。
Map<String, dynamic> _fixture() => asJsonObject(
    File('test/fixtures/graduate_grades.json').readAsStringSync());

class _Graduate implements GraduateRepository {
  @override
  Future<List<(Term, List<Grade>)>> grades() async => parseGrades(_fixture());

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('成绩页不该用到 ${invocation.memberName}');
}

void main() {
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

  testWidgets('成绩页：学期、学分、分数都摆出来', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final courses =
        capabilities.firstWhere((c) => c.id == CapabilityId.courses);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [graduateRepositoryProvider.overrideWithValue(_Graduate())],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: CoursesPage(capability: courses, services: const []),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('2026-2027学年 第一学期'), findsOneWidget);
    expect(find.text('P'), findsOneWidget);
    expect(find.text('92'), findsOneWidget);
    // 没及格的那门不算进学期学分。
    expect(find.text('2 学分'), findsOneWidget);
  });
}
