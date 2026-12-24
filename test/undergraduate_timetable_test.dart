import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/design/sheet.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/graduate/timetable_source.dart' show TermTimetable;
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/jw_timetable.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/timetable/course_sheet.dart';
import 'package:rucgo/ui/timetable/timetable_page.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';

/// 2026-11-28 从本科教务「学生课表」页取下的真实返回（2025-2026 秋季学期，已删去
/// 工号、附件这类字段）。学期清单是从真实清单里挑的几条；未排课那一行是照网页表格
/// 的列编的——真实返回那学期是空的。
Map<String, dynamic> _fixture() => asJsonObject(
    File('test/fixtures/undergraduate_timetable.json').readAsStringSync());

Timetable _timetable() {
  final f = _fixture();
  final (monday, weeks) = parseJwCalendar(f['calendar']);
  return buildJwTimetable(
    const Term(code: '2025-2026-1', name: '2025-2026学年秋季学期'),
    arrangements: f['list'],
    unscheduled: f['nokb'],
    periods: parseJwPeriods(f['modes']),
    firstMonday: monday,
    weekCount: weeks,
  );
}

void main() {
  group('学期', () {
    test('只留在读期间的，寒暑假不列；毕业了没有当前学期', () {
      final f = _fixture();
      final (terms, current) = parseJwTerms(f['terms'], f['user']);

      expect(terms.map((t) => t.code),
          ['2025-2026-4', '2025-2026-2', '2025-2026-1', '2022-2023-1']);
      expect(current, isNull);
    });

    test('毕业了默认最后一个春季或秋季学期，不是空的小学期', () {
      final f = _fixture();
      final (terms, current) = parseJwTerms(f['terms'], f['user']);

      expect(defaultJwTerm(terms, current).code, '2025-2026-2');
    });

    group('学生信息里没有入学年份和学制（2026-12-23 本科同学的真报错）', () {
      final blank = {
        'errorCode': 'success',
        'data': {
          'xsInfo': {'rxnf': null, 'xz_name': null},
        },
      };

      test('有学号就从入学那年列到当前学期', () {
        final (terms, current) = parseJwTerms(_fixture()['terms'], blank,
            enrolledFallback: enrolledYearOf('2025200001'));

        expect(terms.map((t) => t.code),
            ['2026-2027-1', '2025-2026-4', '2025-2026-2', '2025-2026-1']);
        expect(current, '2026-2027-1');
      });

      test('学号也看不出年份就列最近几年', () {
        final (terms, current) = parseJwTerms(_fixture()['terms'], blank);

        expect(terms.map((t) => t.code), containsAll(['2026-2027-1', '2022-2023-1', '2021-2022-2']));
        expect(current, '2026-2027-1');
      });

      test('学号开头不是年份的不猜', () {
        expect(enrolledYearOf('2022200001'), 2022);
        expect(enrolledYearOf('0000000000'), isNull);
        expect(enrolledYearOf('T20220001'), isNull);
      });
    });
  });

  test('大节拆成小节，起止按大节均分', () {
    final periods = parseJwPeriods(_fixture()['modes']);

    expect(periods.length, 14);
    expect((periods[0].from, periods[0].to),
        (const Duration(hours: 8), const Duration(hours: 8, minutes: 45)));
    expect(periods[1].to, const Duration(hours: 9, minutes: 30));
  });

  test('校历给出第一周的星期一与周数', () {
    final (monday, weeks) = parseJwCalendar(_fixture()['calendar']);

    expect(monday, DateTime(2025, 9, 8));
    expect(weeks, 18);
  });

  test('排课按星期节次周次装配，没排课的课也在清单里', () {
    final t = _timetable();
    final parallel = t.courses.firstWhere((c) => c.className == '并行计算01班');
    final blocks = t.meetingsOf(parallel);

    expect(blocks.map((m) => (m.weekday, m.fromPeriod, m.toPeriod)),
        containsAll([(2, 9, 10), (3, 5, 6)]));
    // 第 5 周停了一次。
    expect(blocks.firstWhere((m) => m.weekday == 2).inWeek(5), isFalse);
    expect(blocks.firstWhere((m) => m.weekday == 2).inWeek(6), isTrue);
    expect(t.weekOf(DateTime(2025, 9, 16)), 2);

    final practice = t.courses.firstWhere((c) => c.className == '毕业实习01班');
    expect(t.meetingsOf(practice), isEmpty);
  });

  group('排课节次', () {
    test('两位一节，三节连上也认', () {
      expect(parseJwSlot('20910', null), [(weekday: 2, from: 9, to: 10)]);
      // 2026-12-01 内测同学的真回包：星期五第 11–13 节。
      expect(parseJwSlot('5111213', '511,512,513'), [(weekday: 5, from: 11, to: 13)]);
      expect(parseJwSlot('10102030405', null), [(weekday: 1, from: 1, to: 5)]);
    });

    test('节次不连续时拆成几段', () {
      expect(parseJwSlot('30102050607', null), [
        (weekday: 3, from: 1, to: 2),
        (weekday: 3, from: 5, to: 7),
      ]);
    });

    test('pksj 读不懂时用 pksjmx 兜底，都读不懂给 null', () {
      expect(parseJwSlot('', '405,406'), [(weekday: 4, from: 5, to: 6)]);
      expect(parseJwSlot(null, '612,613,614'), [(weekday: 6, from: 12, to: 14)]);
      expect(parseJwSlot('8', ''), isNull);
      expect(parseJwSlot('20910x', 'abc'), isNull);
      expect(parseJwSlot('20000', null), isNull, reason: '没有第 0 节');
    });

    test('一行读不懂不拖垮整张表，那门课仍在清单里', () {
      final f = _fixture();
      final rows = [...(f['list']['data'] as List)];
      Map<String, dynamic> row(Map<String, dynamic> patch) =>
          {...(rows.first as Map<String, dynamic>), ...patch};
      final t = buildJwTimetable(
        const Term(code: '2025-2026-1', name: '2025-2026学年秋季学期'),
        arrangements: {
          'errorCode': 'success',
          'data': [
            ...rows,
            row({'ktmc_name': '数据库系统01班', 'kc_name': '数据库系统',
                'pksj': '5111213', 'pksjmx': '511,512,513'}),
            row({'ktmc_name': '怪时段01班', 'pksj': '9', 'pksjmx': ''}),
            row({'ktmc_name': '怪状态01班', 'pkztcode': '5'}),
            row({'ktmc_name': '超出作息01班', 'pksj': '41516', 'pksjmx': ''}),
          ],
        },
        unscheduled: f['nokb'],
        periods: parseJwPeriods(f['modes']),
        firstMonday: DateTime(2025, 9, 8),
        weekCount: 18,
      );
      final database = t.courses.firstWhere((c) => c.className == '数据库系统01班');
      expect(t.meetingsOf(database).map((m) => (m.weekday, m.fromPeriod, m.toPeriod)),
          [(5, 11, 13)]);
      for (final name in ['怪时段01班', '怪状态01班', '超出作息01班']) {
        final course = t.courses.firstWhere((c) => c.className == name);
        expect(t.meetingsOf(course), isEmpty, reason: name);
      }
      final parallel = t.courses.firstWhere((c) => c.className == '并行计算01班');
      expect(t.meetingsOf(parallel), isNotEmpty);
    });
  });

  testWidgets('本科身份的课表页画出本科教务的课', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        portalRepositoryProvider.overrideWithValue(_Portal()),
        undergraduateRepositoryProvider.overrideWithValue(_Undergraduate()),
        graduateRepositoryProvider.overrideWithValue(_NoGraduate()),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: MemoryPrefs())),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const Scaffold(body: TimetablePage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('并行计算'), findsWidgets);

    // 没排课的课在「我的课程」里，日程上没有它的位置。
    expect(find.text('毕业实习01班'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        portalRepositoryProvider.overrideWithValue(_Portal()),
        undergraduateRepositoryProvider.overrideWithValue(_Undergraduate()),
        graduateRepositoryProvider.overrideWithValue(_NoGraduate()),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
      ],
      child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => SingleChildScrollView(
            child: CourseListSheet(
              timetable: _timetable(),
              onTap: (course) => showRucSheet<void>(
                context: context,
                builder: (_) => CourseSheet(timetable: _timetable(), course: course, meeting: null, week: 1),
              ),
            ),
          ),
        ),
      ),
    )));
    await tester.ensureVisible(find.text('毕业实习01班'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('毕业实习01班'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(RucSheetFact, '上课时间'), findsOneWidget);
    expect(find.widgetWithText(RucSheetFact, '毕业实习01班'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _Portal implements PortalRepository {
  @override
  Future<Account> account() async => const Account(
        identities: [
          Identity(code: '2022000000', name: '某某', category: '校友', alumni: true,
              orgCode: '101700', orgName: '信息学院', levelText: '本科'),
        ],
        currentCode: '2022000000',
      );

  @override
  Future<Cached<CalendarNotes>?> cachedCalendarNotes(
          {required DateTime from, required DateTime to}) async =>
      null;

  @override
  Future<CalendarNotes> calendarNotes(
          {required DateTime from, required DateTime to}) async =>
      const CalendarNotes.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('课表页不该用到 ${invocation.memberName}');
}

class _Undergraduate implements UndergraduateRepository {
  static const _term = Term(code: '2025-2026-1', name: '2025-2026学年秋季学期');

  @override
  Future<List<Term>> terms() async => const [_term];

  @override
  Future<Cached<List<Term>>?> cachedTerms() async => null;

  @override
  Term defaultTerm(List<Term> terms) => terms.first;

  @override
  Future<TermTimetable> timetable(Term term) async {
    final t = _timetable();
    return TermTimetable(
        t,
        const CourseTints.empty().reconcile(
            [for (final c in t.courses) c.classCode],
            slotCount: 12));
  }

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('课表页不该用到 ${invocation.memberName}');
}

class _NoGraduate implements GraduateRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('本科身份不该用到研究生系统 ${invocation.memberName}');
}
