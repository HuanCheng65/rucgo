import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/course_catalog.dart';
import 'package:rucgo/systems/graduate/course_search.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/undergraduate/jw_courses.dart';
import 'package:rucgo/ui/courses/course_search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 2026-11-29 从研究生系统「课表查询」与本科教务「全校课程表」抓的响应，任课教师
/// 已换成合成值；本科的只留了解析用到的字段。
Object? _fixture(String name) => asJsonAny(File('test/fixtures/$name.json').readAsStringSync());

Object? asJsonAny(String text) => text.trimLeft().startsWith('[') ? asJsonList(text) : asJsonObject(text);

Map<String, dynamic> _graduateRow() =>
    ((((_fixture('graduate_course_search') as Map)['datas'] as Map)['zkbxxck'] as Map)['rows'] as List).first
        as Map<String, dynamic>;

class _Catalog implements CourseCatalog {
  final searched = <(String, String, int)>[];

  /// 第二页起都取不到。
  bool failMore = false;

  @override
  Future<List<Term>> courseTerms() async => parseCourseTerms(_fixture('graduate_course_terms'));

  @override
  Term defaultCourseTerm(List<Term> terms) => terms.first;

  @override
  bool get keywordMatchesTeacher => true;

  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1}) async {
    searched.add((term.code, keyword, page));
    if (failMore && page > 1) throw const FormatException('取不到');
    return parseCoursePage(_fixture('graduate_course_search') as Map<String, dynamic>);
  }
}

class _Prefs implements SharedPreferencesWithCache {
  @override
  String? getString(String key) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('课程查询不该用到 ${invocation.memberName}');
}

CourseSession _span(String span) => CourseSession(slot: null, span: span, room: '');

void main() {
  group('研究生', () {
    test('一门课：学分、学时、容量与选课人数，上课时间按分号分段', () {
      final page = parseCoursePage(_fixture('graduate_course_search') as Map<String, dynamic>);
      expect(page.total, 60);
      final first = page.courses.first;
      expect(first.name, '大数据分析与机器学习');
      expect((first.credits, first.hours, first.capacity, first.enrolled), (2.0, 34, 57, 52));
      expect(first.campus, '通州校区');
      final s = first.sessions.single;
      expect((s.slot, s.span, s.room), ((weekday: 4, firstPeriod: 1, lastPeriod: 4), '1-3,5-8周', '经济学部楼G023'));
      expect(page.courses[2].sessions, hasLength(4));
      expect(page.courses[2].className, contains('EMBA'));
    });

    test('学期清单：DM／MC，第一条是当前学期', () {
      final terms = parseCourseTerms(_fixture('graduate_course_terms'));
      expect(terms.first.code, '20261');
      expect(terms.first.name, '2026-2027学年 第一学期');
    });

    test('整数字段写成 34.0 也收，带小数部分的抛出', () {
      expect(parseGraduateCourse({..._graduateRow(), 'ZXS': 34.0}).hours, 34);
      expect(() => parseGraduateCourse({..._graduateRow(), 'KRL': 57.5}), throwsFormatException);
    });

    test('学分不是数字就抛出，不当作 0', () {
      expect(() => parseGraduateCourse({..._graduateRow(), 'XF': null}), throwsFormatException);
    });

    test('一段上课：集中授课写日期；社会实践之类只写周次，没有时段', () {
      final day = parseGraduateSession('2026-09-05 星期六[1-4节]立德702');
      expect((day.slot?.weekday, day.span, day.room), (6, '2026-09-05', '立德702'));
      final weeksOnly = parseGraduateSession('1-16周');
      expect((weeksOnly.slot, weeksOnly.span), (null, '1-16周'));
      expect(() => parseGraduateSession('星期八[1-2节]'), throwsFormatException);
    });
  });

  group('本科', () {
    test('一门课：没有课容量，修读人数照网页；上课信息按分号分段、单双周即每周', () {
      final page = parseUndergraduateCoursePage(_fixture('undergraduate_course_search') as Map<String, dynamic>);
      expect(page.total, 2691);
      final first = page.courses.first;
      expect((first.name, first.className, first.department), ('微积分CΙ', '微积分CΙ02班', '中法学院'));
      expect((first.credits, first.hours, first.enrolled, first.capacity), (3.0, 64, 60, null));
      expect(first.sessions, hasLength(3));
      final s = first.sessions.first;
      expect((s.slot, s.span, s.room), ((weekday: 1, firstPeriod: 7, lastPeriod: 8), '1-16周', '修远215'));
    });

    test('单双周那一项与教室可空；单周、双周写进周次', () {
      final empty = parseUndergraduateSession('3: 14-16周, ,星期四, 14节, ');
      expect((empty.slot, empty.span, empty.room), ((weekday: 4, firstPeriod: 14, lastPeriod: 14), '14-16周', ''));
      expect(parseUndergraduateSession('1: 1-16周, 单周,星期二, 1-2节, 教一1204').span, '1-16周 单周');
    });

    test('errorCode 不是 success 就抛出', () {
      expect(() => parseUndergraduateCoursePage({'errorCode': 'security.httpstatu.401', 'errorMessage': 'x'}),
          throwsFormatException);
    });
  });

  group('周数与正课', () {
    test('区间、单双周、跟后面一项走的单双周、日期', () {
      expect(sessionWeeks(_span('1-4,6-16周')), 15);
      expect(sessionWeeks(_span('1-16周 单周')), 8);
      expect(sessionWeeks(_span('1-5单周,6-8周')), 6);
      expect(sessionWeeks(_span('1-3,5-8单周')), 4);
      expect(sessionWeeks(_span('2026-09-05')), 1);
      expect(() => sessionWeeks(_span('第一周')), throwsFormatException);
    });

    test('补课的单周排在前面也不当正课；没有时段的不当正课', () {
      final page = parseUndergraduateCoursePage(_fixture('undergraduate_course_search') as Map<String, dynamic>);
      final course = page.courses.firstWhere((c) => c.name == '产业组织理论');
      expect(course.sessions.first.span, '11周');
      expect(mainSession(course.sessions).span, '1-10,12-16周');
      final timed = parseGraduateSession('2-3周 星期一[1-2节]');
      expect(mainSession([_span('1-16周'), timed]), same(timed));
    });
  });

  testWidgets('课程查询：默认学期全部课程；点开看全部时间；搜索与换学期都重新取', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final catalog = _Catalog();
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        courseCatalogProvider.overrideWith((ref) async => catalog),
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
    // 样本一页只有一门，铺不满一屏：不用人点就接着取，取完 60 门的三页为止。
    expect(catalog.searched, [for (var page = 1; page <= 3; page++) ('20261', '', page)]);
    expect(find.text('加载更多'), findsNothing);
    expect(find.text('共 60 门'), findsOneWidget);
    expect(find.text('大数据分析与机器学习'), findsNWidgets(3));

    await tester.tap(find.text('大数据分析与机器学习').first);
    await tester.pumpAndSettle();
    // 三张卡上各一处，展开的面板里一处。
    expect(find.text('1-3,5-8周 · 经济学部楼G023'), findsNWidgets(4));
    await tester.tapAt(const Offset(195, 40));
    await tester.pumpAndSettle();

    // 下一页取不到就停下，留着按钮让人自己点，不一直取。
    catalog.failMore = true;
    await tester.enterText(find.byType(TextField), '机器学习');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(catalog.searched.skip(3), [('20261', '机器学习', 1), ('20261', '机器学习', 2)]);
    catalog.failMore = false;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    // 点了就取到，又接着自动取完。
    expect(catalog.searched.skip(5), [('20261', '机器学习', 2), ('20261', '机器学习', 3)]);

    await tester.tap(find.text('2026-2027学年 第一学期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2025-2026学年 第二学期'));
    await tester.pumpAndSettle();
    expect(catalog.searched, contains(('20252', '机器学习', 1)));
  });
}
