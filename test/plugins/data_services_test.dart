// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/data_services_test.dart
//
// 学校数据过插件：示例应用「调课」（miniapps/examples/reschedule）只改课表，课表页、今天页与
// 上课提醒用的日程、Remi 与迷你应用取的那份一起变；停用就恢复，不重新联网；后台同样生效。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/calendar/schedule_fill.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/data_services.dart';
import 'package:rucgo/plugins/hook_trial.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/assistant_data_provider.dart';
import 'package:rucgo/state/capabilities.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/graduate.dart';
import 'package:rucgo/state/hook_inputs.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/my_courses.dart';
import 'package:rucgo/state/plugged.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/graduate/timetable_source.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';

import '../miniapp/example_apps.dart';
import '../support/undergraduate_timetable.dart';

final _now = DateTime.now();

/// 这一周是第 2 周；第 3 周（下一周）的星期二原来有课。
final _firstMonday = DateTime(_now.year, _now.month, _now.day - (_now.weekday - 1) - 7);
DateTime _nextWeek(int weekday) => DateTime(_firstMonday.year, _firstMonday.month, _firstMonday.day + 14 + weekday - 1);
String _ymd(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

Timetable _school() {
  final t = undergraduateFixtureTimetable();
  return Timetable(
    term: t.term,
    courses: t.courses,
    meetings: t.meetings,
    periodPlans: t.periodPlans,
    firstMonday: _firstMonday,
  );
}

/// 门户的日程里有那节课：看它是不是跟着课表挪走。
class _Portal implements PortalRepository {
  var asked = 0;

  @override
  Future<List<ScheduleDay>> schedule({required DateTime from, required DateTime to}) async {
    asked++;
    final days = [
      for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1)) ScheduleDay(day: d, events: const []),
    ];
    return fillFromTimetable(days, _school());
  }

  @override
  Future<Cached<CalendarNotes>?> cachedCalendarNotes({required DateTime from, required DateTime to}) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _Jw implements UndergraduateRepository {
  final school = _school();

  /// 开过课表页，本机存着一份。
  var stored = true;

  @override
  Future<List<Term>> terms() async => [school.term];

  @override
  Future<Cached<List<Term>>?> cachedTerms() async => Cached(value: await terms(), fetchedAt: _now);

  @override
  Term defaultTerm(List<Term> terms) => terms.first;

  @override
  Future<TermTimetable> timetable(Term term) async => TermTimetable(school, const CourseTints.empty());

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async =>
      stored ? Cached(value: await timetable(term), fetchedAt: _now) : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

/// 研究生系统：课表同 [_Jw]，方案里就是这几门。
class _Yjs implements GraduateRepository {
  final school = _school();

  @override
  Future<List<Term>> terms() async => [school.term];

  @override
  Term defaultTerm(List<Term> terms) => terms.first;

  @override
  Future<TermTimetable> timetable(Term term) async => TermTimetable(school, const CourseTints.empty());

  @override
  Future<List<(Term, List<Grade>)>> grades() async => const [];

  @override
  Future<StudyPlan> studyPlan() async => StudyPlan(
        name: '',
        total: 20,
        categories: const [PlanCategory(code: '1', name: '专业课', minimum: 20)],
        pooled: null,
        courses: [
          for (final c in school.courses)
            PlanCourse(code: c.courseCode, name: c.courseName, categoryCode: '1', credits: 2, requirement: ''),
        ],
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

/// 课表里只留第一门课。
class _FirstCourseOnly extends Plugin {
  @override
  String get id => 'test.first';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.after(timetableData, (t, _) => Timetable(
        term: t.term,
        courses: [t.courses.first],
        meetings: t.meetingsOf(t.courses.first),
        periodPlans: t.periodPlans,
        firstMonday: t.firstMonday,
      ));
}

/// 这门课一周三次，另外两次不动。
const _rest = ['3 12 理工配楼二层', '7 16 教一1302'];

class _AppCaller implements CapabilityCaller {
  @override
  String get id => rescheduleApp.caller;
  @override
  String get name => rescheduleApp.name;
  @override
  Set<String> get scopes => rescheduleApp.scopes;
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late _Portal portal;
  late _Jw jw;

  ProviderContainer open({bool warm = true}) {
    final container = ProviderContainer(retry: (_, _) => null, overrides: [
      portalRepositoryProvider.overrideWithValue(portal),
      undergraduateRepositoryProvider.overrideWithValue(jw),
      graduateRepositoryProvider.overrideWithValue(_Yjs()),
      warmHooksProvider.overrideWithValue(warm),
      accountProvider.overrideWith((ref) async => const Account(identities: [
            Identity(code: '1', name: '张宇', category: '学生', alumni: false, orgCode: '', orgName: '', levelText: '本科'),
          ], currentCode: '1')),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  /// 应用自己存下的一次调课：下周二的并行计算挪到周三第 1–2 节，换教室。
  List<Object?> moved({String room = '公教一楼1201'}) => [
        {
          'id': '1',
          'course': '并行计算',
          'date': _ymd(_nextWeek(2)),
          'to': {'date': _ymd(_nextWeek(3)), 'fromPeriod': 1, 'toPeriod': 2, 'room': room},
        },
      ];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('reschedule');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    portal = _Portal();
    jw = _Jw();
    UserApps.installed = const [];
  });

  tearDown(() async {
    UserApps.installed = const [];
    MiniAppHosts.stopAll();
    await pumpEventQueue();
    await dir.delete(recursive: true);
  });

  Future<void> save(List<Object?> changes) => CallerStores(() async => Directory('${dir.path}/capabilities'))
      .write(rescheduleApp.caller, (m) => m['changes'] = changes);

  Future<List<String>> classes(Future<List<ScheduleDay>> days) async => [
        for (final d in await days)
          for (final e in d.events)
            if (e.title == '并行计算01班' && !d.day.isBefore(_nextWeek(1))) '${d.day.weekday} ${e.from.hour} ${e.location}',
      ];

  Future<List<ScheduleDay>> outlook(ProviderContainer c) async => (await c.readSettled(scheduleOutlookProvider.future)).days;

  Future<void> until(Future<bool> Function() ok) async {
    for (var i = 0; i < 100; i++) {
      if (await ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('等了 5 秒还没变');
  }

  test('一个只改课表的应用，几处一起变；改主意、停用都不重新联网', () async {
    await save(moved());
    UserApps.installed = const [rescheduleApp];
    final c = open();
    c.listen(scheduleOutlookProvider, (_, _) {});

    const want = ['3 8 公教一楼1201', ..._rest];
    expect(await classes(outlook(c)), want, reason: '今天页、磁贴、上课提醒、小组件');
    final asked = portal.asked;

    final source = c.read(timetablesProvider(true));
    final table = (await source.timetable(jw.school.term)).timetable;
    final meetings = table.meetings.where((m) => table.courseOf(m).courseName == '并行计算');
    expect(meetings.where((m) => m.weekday == 3 && m.weeksLabel == '3').single.room, '公教一楼1201', reason: '课表页、系统日历');
    expect(meetings.where((m) => m.weekday == 2).every((m) => m.weeks[2] == '0'), isTrue);
    expect((await source.school.timetable(jw.school.term)).timetable, same(jw.school), reason: '学校的原样不动');

    final remi = c.read(assistantDataProvider)('中关村校区');
    expect(await classes(remi.schedule(_nextWeek(1), _nextWeek(7))), want, reason: 'Remi');
    final got = await c.read(capabilityRegistryProvider).call('academic.timetable.get@1', {}, _AppCaller()) as Map;
    expect('$got', contains('公教一楼1201'), reason: 'Remi 与迷你应用的课表');

    // 应用里改成别的教室：不用重开。
    final before = portal.asked;
    // 应用自己存的它当然知道；这里是替它存，先关掉后台那一份，要用时重新起、读到新值。
    MiniAppHosts.stop(rescheduleApp.id);
    await c.read(capabilityRegistryProvider).call(
      'store.set@1',
      {'key': 'changes', 'value': moved(room: '明德楼0302')},
      _AppCaller(),
    );
    await until(() async => (await classes(outlook(c))).first == '3 8 明德楼0302');
    expect(portal.asked, before, reason: '不为插件联网');
    expect(asked, 2);

    // 停用：回到学校的样子。
    UserApps.installed = const [];
    UserApps.changes.value++;
    await until(() async => (await classes(outlook(c))).first.startsWith('2 16'));
    expect(portal.asked, before);
    expect((await source.timetable(jw.school.term)).timetable, same(jw.school));
  });

  test('后台取数的那个容器里同样生效，用到才起', () async {
    await save(moved());
    UserApps.installed = const [rescheduleApp];
    final c = open(warm: false);
    expect(await classes(outlook(c)), ['3 8 公教一楼1201', ..._rest]);
  });

  test('没存过课表时的「我的课程」、学分进度里的本学期课，也是改过的那份', () async {
    jw.stored = false;
    final c = open();
    c.listen(myCoursesProvider, (_, _) {});
    c.listen(creditProgressProvider, (_, _) {});
    Future<int> mine() async => (await c.readSettled(myCoursesProvider.future)).length;
    Future<double> taking() async => (await c.readSettled(creditProgressProvider.future)).studying;
    final (all, credits) = (await mine(), await taking());
    expect(all, greaterThan(1));

    final kernel = c.read(pluginKernelProvider);
    await kernel.install(_FirstCourseOnly());
    await until(() async => await mine() == 1 && await taking() < credits);
    await kernel.uninstall('test.first');
    await until(() async => await mine() == all && await taking() == credits);
  });

  test('应用出错时用学校的，不影响显示', () async {
    // 第 99 节不存在：还原时报错。
    await save([
      {...moved().single! as Map, 'to': {'date': _ymd(_nextWeek(3)), 'fromPeriod': 99, 'toPeriod': 99, 'room': ''}},
    ]);
    UserApps.installed = const [rescheduleApp];
    final c = open();
    expect((await classes(outlook(c))).first, startsWith('2 16'));
  });

  test('课表交给应用再原样交回，丢不了东西；停课、新加的课', () {
    final school = _school();
    final json = timetableDataJson(school);
    final back = timetableFromData(json, school);
    expect(back.courses, hasLength(school.courses.length));
    for (final (i, c) in back.courses.indexed) {
      expect(c.placement, school.courses[i].placement);
    }
    expect(back.meetings.toSet(), school.meetings.toSet());

    final added = timetableFromData({
      ...json,
      'courses': [
        {
          'name': '自习',
          'meetings': [
            {'weekday': 7, 'fromPeriod': 1, 'toPeriod': 2, 'weeks': [1, 2, 4]},
          ],
        },
      ],
    }, school);
    expect(added.meetings.single.weeksLabel, '1-2,4');
    expect(tintsFor(added, const CourseTints.empty(), slots: 8).slots, hasLength(1));
  });

  test('试跑用的真实数据是应用改之前的：装着的那一版不会先改一遍', () async {
    await save(moved());
    UserApps.installed = const [rescheduleApp];
    final c = open();
    for (final service in ['data.timetable@1', 'data.schedule@1']) {
      final input = await realHookInput(c, service);
      Object? given;
      final trial = HookTrial(app: 'x', call: (_, args, result) async => given = result)..real = (_) async => input;
      final r = await trial.run((index: 0, kind: 'after', name: service));
      expect((r.error, r.text), (null, '没有改动。'));
      expect('$given', contains('并行计算'));
      if (service == 'data.timetable@1') expect('$given', isNot(contains('公教一楼1201')));
    }
    expect(await realHookInput(c, 'agent.prompt.turn@1'), isNull);
  });

  test('没有插件时交出的就是学校那一份', () async {
    final kernel = Kernel();
    await kernel.install(SchoolDataPlugin());
    final school = _school();
    expect(await kernel.call(timetableData, DataRequest(school.term, Future.value(school))), same(school));
  });
}
