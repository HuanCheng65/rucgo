import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart' show DioException, HttpClientAdapter, RequestOptions, ResponseBody;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/plugins/data_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugins.dart';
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
import 'package:rucgo/ui/timetable/timetable_page.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';


Map<String, dynamic> _fixture() => asJsonObject(
    File('test/fixtures/undergraduate_timetable.json').readAsStringSync());

const _term = Term(code: '2025-2026-1', name: '2025-2026学年秋季学期');

TermTimetable _loaded() {
  final f = _fixture();
  final (monday, weeks) = parseJwCalendar(f['calendar']);
  final t = buildJwTimetable(_term,
      arrangements: f['list'],
      unscheduled: f['nokb'],
      periods: parseJwPeriods(f['modes']),
      firstMonday: monday,
      weekCount: weeks);
  return TermTimetable(
      t, const CourseTints.empty().reconcile([for (final c in t.courses) c.classCode], slotCount: 12));
}

/// 本科教务的替身：联网那一步由 [network] 决定，缓存由 [cache] 决定。
class _Source implements UndergraduateRepository {
  _Source({required this.network, this.cache, this.termsAt});

  Future<TermTimetable> Function() network;
  final Future<Cached<TermTimetable>?> Function()? cache;
  var fetches = 0;

  /// 存着的学期清单是什么时候取的。
  final DateTime? termsAt;

  @override
  Future<List<Term>> terms() async {
    fetches++;
    return const [_term];
  }

  @override
  Future<Cached<List<Term>>?> cachedTerms() async =>
      cache == null ? null : Cached(value: const [_term], fetchedAt: termsAt ?? DateTime(2026, 11, 30));

  @override
  Term defaultTerm(List<Term> terms) => terms.first;

  @override
  Future<TermTimetable> timetable(Term term) => network();

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) =>
      cache?.call() ?? Future.value(null);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('课表页不该用到 ${invocation.memberName}');
}

Future<void> _show(WidgetTester tester, _Source source) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      portalRepositoryProvider.overrideWithValue(_Portal()),
      undergraduateRepositoryProvider.overrideWithValue(source),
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
}

/// 一小步一小步地往前拨钟：一步拨太大，延迟出现的圈来不及画出来。
Future<void> _wait(WidgetTester tester, int seconds) async {
  for (var i = 0; i < seconds * 4; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

/// 2026-12-01 内测：课表页转了一分钟以上，没有报错，下拉以后屏幕上两个圈。
void main() {
  testWidgets('联网一直不回：到时限就说出来，不再转圈', (tester) async {
    final hang = Completer<TermTimetable>();
    await _show(tester, _Source(network: () => hang.future));
    await _wait(tester, 2);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await _wait(tester, 44);
    await tester.pumpAndSettle();
    expect(find.text('学校系统太久没有回应，再试一次'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('有缓存时先画缓存，联网卡住也照样看得到课', (tester) async {
    final hang = Completer<TermTimetable>();
    final cached = _loaded();
    await _show(
        tester,
        _Source(
            network: () => hang.future,
            cache: () async => Cached(value: cached, fetchedAt: DateTime(2026, 11, 30))));
    await _wait(tester, 1);
    expect(find.text('并行计算'), findsWidgets);

    await _wait(tester, 46);
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);
    expect(find.text('学校系统太久没有回应，再试一次'), findsOneWidget);
  });

  testWidgets('存着的 6 小时内取过：不联网；下拉照样重取', (tester) async {
    final loaded = _loaded();
    final at = DateTime.now().subtract(const Duration(hours: 5));
    final source = _Source(
        network: () async => loaded, termsAt: at, cache: () async => Cached(value: loaded, fetchedAt: at));
    await _show(tester, source);
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(source.fetches, 0);

    // 时间线停在今天，不在最顶上，手势下拉到不了顶：直接叫下拉那一下。
    await tester.widget<RucPage>(find.byType(RucPage)).onRefresh!();
    await tester.pumpAndSettle();
    expect(source.fetches, 1);
  });

  testWidgets('存着的过了 6 小时：先画出来，再联网', (tester) async {
    final loaded = _loaded();
    final at = DateTime.now().subtract(const Duration(hours: 7));
    final source = _Source(
        network: () async => loaded, termsAt: at, cache: () async => Cached(value: loaded, fetchedAt: at));
    await _show(tester, source);
    await tester.pumpAndSettle();
    expect(source.fetches, 1);
  });

  testWidgets('存着的那份读不懂：当作没有，照样联网', (tester) async {
    final source = _Source(
        network: () async => _loaded(),
        cache: () async => throw const FormatException('旧格式'));
    await _show(tester, source);
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);
    expect(source.fetches, 1);
  });

  testWidgets('改课表的插件装上、撤掉：照存着的那份重画，不联网', (tester) async {
    final loaded = _loaded();
    final source = _Source(
        network: () async => loaded,
        cache: () async => Cached(value: loaded, fetchedAt: DateTime(2026, 11, 30)));
    await _show(tester, source);
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);

    final kernel = ProviderScope.containerOf(tester.element(find.byType(TimetablePage))).read(pluginKernelProvider);
    await kernel.install(_NoCourses());
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsNothing);

    await kernel.uninstall('test.none');
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);
    expect(source.fetches, 1);
  });

  testWidgets('没网时停在错误上：网一通自己重取，不用点重试', (tester) async {
    final source = _Source(network: () => Future.error(DioException.connectionError(
        requestOptions: RequestOptions(), reason: 'Failed host lookup')));
    await _show(tester, source);
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsNothing);

    source.network = () async => _loaded();
    // 别的请求有了回应，就是网通了。
    final http = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: _Answers());
    await tester.runAsync(() async {
      await http.trace(Uri.parse('https://up.example.invalid/a'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);
  });

  testWidgets('加载中下拉：接着等那一次，正文里不再多一个圈', (tester) async {
    final hang = Completer<TermTimetable>();
    final source = _Source(network: () => hang.future);
    await _show(tester, source);
    await _wait(tester, 2);

    await tester.fling(find.byType(CustomScrollView), const Offset(0, 400), 1000);
    await _wait(tester, 2);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    // 下拉的圈是 RefreshProgressIndicator；正文里那个是 CircularProgressIndicator。
    expect(find.byType(CircularProgressIndicator), findsNothing,
        reason: '下拉的圈之外不该再有一个');
    expect(source.fetches, 1, reason: '下拉不另起一次请求');

    hang.complete(_loaded());
    await tester.pumpAndSettle();
    expect(find.text('并行计算'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

class _Answers implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async =>
      ResponseBody.fromString('ok', 200);

  @override
  void close({bool force = false}) {}
}

/// 一门课都不上了。
class _NoCourses extends Plugin {
  @override
  String get id => 'test.none';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.intercept(timetableData, (r, next) async {
        final t = await next(r);
        return Timetable(
            term: t.term, courses: const [], meetings: const [], periodPlans: t.periodPlans, firstMonday: t.firstMonday);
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

class _NoGraduate implements GraduateRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('本科身份不该用到研究生系统 ${invocation.memberName}');
}
