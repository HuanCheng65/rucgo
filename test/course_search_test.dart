import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/graduate/course_search.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/ui/courses/course_search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 2026-11-29 从研究生系统「课表查询」抓的响应，任课教师已换成合成值。
Object? _fixture(String name) => asJsonAny(File('test/fixtures/$name.json').readAsStringSync());

Object? asJsonAny(String text) => text.trimLeft().startsWith('[') ? asJsonList(text) : asJsonObject(text);

class _Repo implements GraduateRepository {
  final searched = <(String, String, int)>[];

  @override
  Future<List<Term>> courseTerms() async => parseCourseTerms(_fixture('graduate_course_terms'));

  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1, int pageSize = 20}) async {
    searched.add((term.code, keyword, page));
    final first = parseCoursePage(_fixture('graduate_course_search') as Map<String, dynamic>);
    return (total: first.total, courses: first.courses);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('测试没用到 ${invocation.memberName}');
}

class _Prefs implements SharedPreferencesWithCache {
  @override
  String? getString(String key) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('课程查询不该用到 ${invocation.memberName}');
}

void main() {
  group('解析', () {
    test('一门课：学分、学时、容量与选课人数，上课时间按分号分段', () {
      final page = parseCoursePage(_fixture('graduate_course_search') as Map<String, dynamic>);
      expect(page.total, 60);
      final first = page.courses.first;
      expect(first.name, '大数据分析与机器学习');
      expect((first.credits, first.hours, first.capacity, first.enrolled), (2.0, 34, 57, 52));
      expect(first.campus, '通州校区');
      expect(first.sessions, ['1-3,5-8周 星期四[1-4节]经济学部楼G023']);
      expect(page.courses[2].sessions, hasLength(4));
      expect(page.courses[2].className, contains('EMBA'));
    });

    test('学期清单：DM／MC，第一条是当前学期', () {
      final terms = parseCourseTerms(_fixture('graduate_course_terms'));
      expect(terms.first.code, '20261');
      expect(terms.first.name, '2026-2027学年 第一学期');
    });

    test('整数字段写成 34.0 也收，带小数部分的抛出', () {
      final row = ((((_fixture('graduate_course_search') as Map)['datas'] as Map)['zkbxxck'] as Map)['rows'] as List)
          .first as Map<String, dynamic>;
      expect(CourseOffering.fromJson({...row, 'ZXS': 34.0}).hours, 34);
      expect(() => CourseOffering.fromJson({...row, 'KRL': 57.5}), throwsFormatException);
    });

    test('学分不是数字就抛出，不当作 0', () {
      final row = {
        ...((((_fixture('graduate_course_search') as Map)['datas'] as Map)['zkbxxck'] as Map)['rows'] as List).first
            as Map<String, dynamic>,
        'XF': null,
      };
      expect(() => CourseOffering.fromJson(row), throwsFormatException);
    });
  });

  testWidgets('课程查询：默认当前学期全部课程；搜索与换学期都重新取', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        graduateRepositoryProvider.overrideWithValue(repo),
        preferencesProvider.overrideWithValue(_Prefs()),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const CourseSearchPage(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(repo.searched.single, ('20261', '', 1));
    expect(find.text('共 60 门'), findsOneWidget);
    expect(find.text('大数据分析与机器学习'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '机器学习');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(repo.searched.last, ('20261', '机器学习', 1));

    await tester.tap(find.text('2026-2027学年 第一学期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2025-2026学年 第二学期'));
    await tester.pumpAndSettle();
    expect(repo.searched.last, ('20252', '机器学习', 1));
  });
}
