import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/exports.dart';
import 'package:rucgo/miniapp/studio/devtool.dart';
import 'package:rucgo/miniapp/studio/sandbox.dart';
import 'package:rucgo/miniapp/studio/studio.dart';
import 'package:rucgo/workspace/workspace.dart';
import 'package:rucgo/state/page_trial.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/auth/topology.dart' show portalSystem;
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/ui/assistant/view_components.dart';
import 'package:rucgo/agent/campus/images.dart' show numberImage;
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/ui/intake/intake_actions.dart';
import 'package:rucgo/ui/intake/intake_sheet.dart' show IntakeSource;
import 'package:rucgo/ui/intake/share_app.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/ui/notices/notice_detail_page.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/agenda/school.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/design/components.dart' show RucListRow;
import 'package:rucgo/design/sheet.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/plugins/agenda_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/courses/obe_book.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/state/obe_book.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/finance/finance.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/graduate/timetable_source.dart' show TermTimetable;
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/agenda/event_editor.dart';
import 'package:rucgo/ui/agenda/event_sheet.dart';
import 'package:rucgo/ui/agenda/source_notes.dart';
import 'package:rucgo/ui/agenda/todo_row.dart';
import 'package:rucgo/ui/agenda/todos_page.dart';
import 'package:rucgo/ui/handin/handin_page.dart';
import 'package:rucgo/ui/finance/finance_pages.dart';
import 'package:rucgo/ui/repair/repair_detail_page.dart';
import 'package:rucgo/ui/timetable/day_row.dart';
import 'package:rucgo/ui/timetable/timetable_page.dart';

import '../agent/scripted_model.dart';
import '../miniapp/example_apps.dart' show absencesApp, loansApp;
import '../support/calendar.dart';
import '../support/fills.dart';
import '../support/reminders.dart';
import '../voice/fake_voice.dart' show FakeRecorder, MemorySecrets;
import 'school_todos_test.dart' show Finance, fee, record, ticket;

/// 给了 AGENDA_SHOTS（一个文件夹）就把各屏存成图，用来对照原型。
final _shots = Platform.environment['AGENDA_SHOTS'];
final _boundary = GlobalKey();

/// 最近一次 [_show] 用的录音，识别出来的是 [_said]。
late FakeRecorder _recorder;
String _said = '';

/// 最近一次 [_show] 用的作业存储。
late MemoryHandinStore _handins;

Future<void> _loadFonts() async {
  if (_shots == null) return;
  Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
  for (final (family, path) in [
    ('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc'),
    ('MaterialIcons',
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
    ('Manrope', 'assets/fonts/Manrope.ttf'),
  ]) {
    await (FontLoader(family)..addFont(file(path))).load();
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

final _today = dateOf(DateTime.now());
final _monday = mondayOf(_today);

const _starts = ['08:00', '08:45', '10:00', '10:45', '12:00', '12:45', '14:00', '14:45', '16:00', '16:45', '18:00', '18:45', '19:40'];

Duration _clock(String s) => Duration(hours: int.parse(s.substring(0, 2)), minutes: int.parse(s.substring(3)));

/// 第 16 周，周一到周五都有课。
Timetable _timetable() {
  const courses = [
    ('W01', '网络与通信', '鄂金龙'),
    ('D01', '数据库系统', '赵清'),
    ('J01', '计量经济学', '陈默'),
    ('Y01', '学术英语写作', '林悦'),
  ];
  Meeting on(String code, int weekday, int from, int to, String room) => Meeting(
        classCode: code,
        weekday: weekday,
        fromPeriod: from,
        toPeriod: to,
        room: room,
        roomCode: room,
        weeksLabel: '1-18',
        weeks: '1' * 18,
        planCode: 'p',
      );
  return Timetable(
    term: const Term(code: '2026-2027-1', name: '2026-2027学年秋季学期'),
    courses: [
      for (final (code, name, teacher) in courses)
        CourseTask(
          classCode: code,
          courseCode: code,
          courseName: name,
          className: '$name${code.substring(1)}班',
          teachers: teacher,
          department: '信息学院',
          campus: '中关村',
          mode: '',
          placement: '',
          firstDay: null,
          remark: '',
        ),
    ],
    meetings: [
      on('W01', 2, 7, 8, '立德807'),
      on('W01', 4, 3, 4, '立德807'),
      on('D01', 1, 1, 2, '立德0506'),
      on('D01', 4, 7, 8, '立德0506'),
      on('J01', 3, 3, 4, '明德主楼0302'),
      on('J01', 5, 7, 8, '明德主楼0302'),
      on('Y01', 2, 1, 2, '公共教学二楼2104'),
      on('Y01', 5, 1, 2, '公共教学二楼2104'),
    ],
    periodPlans: {
      'p': [
        for (final (i, s) in _starts.indexed)
          Period(index: i + 1, name: '第${i + 1}节', from: _clock(s), to: _clock(s) + const Duration(minutes: 45)),
      ],
    },
    firstMonday: addDays(_monday, -15 * 7),
  );
}

const _term = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');

class _Source implements UndergraduateRepository {
  final _loaded = TermTimetable(
      _timetable(), const CourseTints.empty().reconcile(['W01', 'D01', 'J01', 'Y01'], slotCount: 12));

  @override
  Future<List<Term>> terms() async => const [_term];
  @override
  Future<Cached<List<Term>>?> cachedTerms() async => Cached(value: const [_term], fetchedAt: DateTime.now());
  @override
  Term defaultTerm(List<Term> terms) => terms.first;
  @override
  Future<TermTimetable> timetable(Term term) async => _loaded;
  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async => Cached(value: _loaded, fetchedAt: DateTime.now());

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _Portal implements PortalRepository {
  @override
  Future<Account> account() async => const Account(identities: [
        Identity(code: '1', name: '某某', category: '学生', alumni: false, orgCode: '1', orgName: '信息学院', levelText: '本科'),
      ], currentCode: '1');

  /// 门户给的与课表推出来的一样。
  @override
  Future<List<ScheduleDay>> schedule({required DateTime from, required DateTime to}) async =>
      timetableDays(_timetable(), const CalendarNotes.empty(), from, to);

  @override
  Future<Cached<CalendarNotes>?> cachedCalendarNotes({required DateTime from, required DateTime to}) async => null;
  @override
  Future<CalendarNotes> calendarNotes({required DateTime from, required DateTime to}) async => const CalendarNotes.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _NoGraduate implements GraduateRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

String _date(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

/// [days] 天后截止。
EvaluationReminder _evaluation(int days) => EvaluationReminder(
      round: EvaluationRound(
        batch: jwBatch({
          'id': 'b1',
          'pjpc_name': '期末评教',
          'kssj': '${_date(addDays(_today, -10))} 00:00:00',
          'jssj': '${_date(addDays(_today, days))} 00:00:00',
          'pjdffscode': '1',
        }),
        forbidden: false,
        courses: [
          for (final name in const ['网络与通信', '数据库系统', '计量经济学'])
            jwCourse({'ids': name, 'kc_name': name, 'sfsavecode': '0', 'sfsubmitcode': '0'}),
        ],
      ),
    );

/// 今天两件、本周一件、没有截止的一件，还有一件做完的。
AgendaBook _book() {
  final friday = addDays(_monday, 4);
  return const AgendaBook().apply([
    AddTodo('提交班级信息表', due: TodoDue.at(_today.add(const Duration(hours: 22)))),
    AddTodo('计量经济学作业',
        due: TodoDue.at(friday.add(const Duration(hours: 14))),
        about: [AgendaLink(to: courseId('计量经济学01班'), title: '计量经济学')],
        origin: const TodoOrigin(kind: 'text', quote: '第八章习题 1、3、5，周五上课前交纸质版')),
    const AddTodo('归还借阅的图书'),
    const AddTodo('领取学生证'),
    const CompleteTodo('personal:4'),
    AddEvent(SingleEvent(
      title: '小组讨论',
      place: '图书馆研讨间',
      start: _today.add(const Duration(hours: 16)),
      end: _today.add(const Duration(hours: 17)),
      allDay: false,
    )),
  ], now: DateTime.now(), starts: (_) => const []).book;
}

/// 接下来 [failSaves] 次存盘失败。
class _Store extends MemoryAgendaStore {
  _Store(super.book);

  int failSaves = 0;

  @override
  Future<void> write(AgendaBook book) async {
    if (failSaves > 0) {
      failSaves--;
      throw const FileSystemException('磁盘已满');
    }
    await super.write(book);
  }
}

/// 点 [finder] 找到的、露在外面的头一个。日程页一打开就滚到今天，到了周五，本周前几天的行在顶栏下面，或者
/// 还没有画出来：先往回滚。
Future<void> _revealAndTap(WidgetTester tester, Finder finder) async {
  final shown = finder.hitTestable();
  for (var i = 0; i < 10 && shown.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 150));
    await tester.pumpAndSettle();
  }
  await tester.tap(shown.first);
}

Future<_Store> _show(WidgetTester tester, Widget page,
    {AgendaBook? book, Kernel? kernel, ScriptedModel? model, Widget Function(Widget app)? around, bool share = false, Brightness brightness = Brightness.light, bool examsFail = false, int evaluationDays = 9, bool settle = true, (ObeBook, List<ObeHomework>)? obe, List<FeeItem> fees = const [], List<RepairTicket> repairs = const []}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final store = _Store(book ?? _book());
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      agendaStoreProvider.overrideWithValue(store),
      voiceRecorderProvider.overrideWithValue(_recorder = FakeRecorder()),
      speechTranscriberProvider.overrideWithValue((_, _, _) async => _said),
      handinStoreProvider.overrideWithValue(_handins = MemoryHandinStore()),
      if (obe case (final book, final works)) ...[
        obeStoreProvider.overrideWithValue(MemoryObeStore(book)),
        obeContentProvider.overrideWith((ref) async =>
            [ObeCourseContent(course: const ObeCourse(id: 'x', name: '网络与通信'), homeworks: works)]),
      ],
      preferencesProvider.overrideWithValue(MemoryPrefs({
        SettingKeys.locale: 'zh',
        if (repairs.isNotEmpty) RepairKeys.submitted: true,
        AssistantKeys.provider: 'deepseek',
      })),
      secretStoreProvider.overrideWithValue(
          MemorySecrets()..values.addAll({if (model != null) AssistantKeys.apiKey: 'sk-test'})),
      if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
      portalRepositoryProvider.overrideWithValue(_Portal()),
      undergraduateRepositoryProvider.overrideWithValue(_Source()),
      graduateRepositoryProvider.overrideWithValue(_NoGraduate()),
      calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: MemoryPrefs())),
      evaluationReminderProvider.overrideWith((ref) async => _evaluation(evaluationDays)),
      financeRepositoryProvider.overrideWithValue(Finance(fresh: record(fees))),
      repairTicketsProvider.overrideWith((ref) async => repairs),
      repairDetailProvider.overrideWith((ref, _) => throw StateError('测试里没有详情')),
      if (share) ...localOnly else ...[
      examsProvider.overrideWith((ref) async => examsFail
          ? throw const FormatException('考试安排的 data 不是数组')
          : [
              (
                const ExamBatch(id: 'e', term: '2026-2027-1', name: '期末考试', note: null),
                [
                  Exam(
                    course: '学术英语写作',
                    time: '${_date(addDays(_monday, 4))} 10:00',
                    session: '第一周上午',
                    weekday: 5,
                    room: '公共教学一楼1203',
                    seat: '18',
                    className: '学术英语写作01班',
                    conflict: false,
                  ),
                ],
              ),
            ]),
      myReservationsProvider.overrideWith((ref) async => [
            Reservation(
              site: librarySite,
              id: '1',
              roomName: '立德楼研讨室305',
              date: addDays(_monday, 2),
              from: const Duration(hours: 14),
              to: const Duration(hours: 16),
              status: 0,
              statusText: '已预约',
              signText: '',
            ),
          ]),
      ],
    ],
    child: RepaintBoundary(
      key: _boundary,
      child: around != null ? around(page) : MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(brightness),
        builder: kernel == null ? fillsHost : (_, child) => PluginHost(kernel: kernel, child: child!),
        // 待办页自己有 Scaffold，套两层提示条就不在它那一层。
        home: page is TodosPage ? page : Scaffold(body: page),
      ),
    ),
  ));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  return store;
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('OBE 作业：能勾掉；截止了的单列在最后，不催', (tester) async {
    ObeHomework work(String title, int days) => ObeHomework(
        id: title, title: title, text: '', due: _today.add(Duration(days: days, hours: 22)), finished: false);
    await _show(tester, const TodosPage(),
        obe: (ObeBook(since: {'x': _today.subtract(const Duration(days: 30))}), [work('期末报告', 28), work('卫星通信', -8)]));
    await tester.scrollUntilVisible(find.text('卫星通信'), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('，未提交'), findsOneWidget);
    expect(tester.getTopLeft(find.text('卫星通信')).dy, greaterThan(tester.getTopLeft(find.text('期末报告')).dy));
    await _shot(tester, 'todos-obe');
    await tester.tap(find.descendant(
        of: find.ancestor(of: find.text('卫星通信'), matching: find.byType(TodoRow)), matching: find.byType(TodoTick)));
    // 圈画满了才动。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('卫星通信'), findsNothing);
    expect(find.text('已完成'), findsOneWidget);
  });

  testWidgets('待办页：自己的与评教排在一起，勾选后进已完成，可以撤销', (tester) async {
    final store = await _show(tester, const TodosPage());
    expect(find.text('提交班级信息表'), findsOneWidget);
    expect(find.text('完成 3 门课的评教'), findsOneWidget);
    expect(find.text('已完成 1'), findsOneWidget);
    await _shot(tester, 'todos');

    await tester.tap(find.descendant(
        of: find.ancestor(of: find.text('提交班级信息表'), matching: find.byType(TodoRow)), matching: find.byType(TodoTick)));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(store.book.todos['personal:1']!.doneAt, isNotNull);
    expect(find.text('已完成 2'), findsOneWidget);
    await _shot(tester, 'todos-done');

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(store.book.todos['personal:1']!.doneAt, isNull);
    expect(find.text('已完成 1'), findsOneWidget);
  });

  testWidgets('待办页：勾掉的一条从原位收起，下面的跟着上来；减少动态效果时直接让位', (tester) async {
    for (final reduced in [false, true]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pumpWidget(const SizedBox());
      final store = await _show(tester, const TodosPage());
      final row = find.ancestor(of: find.text('提交班级信息表'), matching: find.byType(TodoRow));
      final below = tester.getTopLeft(find.text('归还借阅的图书')).dy;
      await tester.tap(find.descendant(of: row, matching: find.byType(TodoTick)));
      // 圈画满、存好以后才动。
      while (store.book.todos['personal:1']!.doneAt == null) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final moving = tester.getTopLeft(find.text('归还借阅的图书')).dy;
      if (reduced) {
        expect(row, findsNothing);
      } else {
        expect(row, findsOneWidget);
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(row, findsNothing);
      final end = tester.getTopLeft(find.text('归还借阅的图书')).dy;
      expect(end, lessThan(below));
      expect(moving, reduced ? end : greaterThan(end));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('重复：从每周换成每天，星期与周次收起的途中还是原来的样子', (tester) async {
    await _show(
        tester,
        Builder(
            builder: (context) => Center(
                child: TextButton(onPressed: () => EventEditor.add(context, _today), child: const Text('开')))),
        book: const AgendaBook());
    Future<void> tap(String text) async {
      await tester.tap(find.text(text).last);
      await tester.pumpAndSettle();
    }

    await tap('开');
    await tap('重复');
    await tap('每周');
    expect(find.text('周次'), findsOneWidget);
    await tester.tap(find.text('每天'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('周次'), findsOneWidget);
    expect(find.text('结束'), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.text('周次'), findsNothing);
    // 不重复：下面一整组收起，也不是先空掉。
    await tester.tap(find.text('不重复').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('学期末'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('学期末'), findsNothing);
  });

  testWidgets('待办页：欠费与退回的报修，各去各的页面，能隐藏', (tester) async {
    final year = DateTime.now().year - 1;
    final store = await _show(tester, const TodosPage(),
        fees: [fee(year, '学费', 500000), fee(year, '住宿费', 90000)],
        repairs: [ticket('p1', RepairKind.network, RepairState.returned, toModify: true)]);
    expect(find.text('缴纳 $year 年度学费'), findsOneWidget);
    await _shot(tester, 'todos-school');

    await tester.tap(find.text('查看缴费').first);
    await tester.pumpAndSettle();
    expect(find.byType(FeesPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('去修改'));
    await tester.pumpAndSettle();
    expect(find.byType(RepairDetailPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();

    await tester.longPress(find.text('修改网络报修'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏'));
    await tester.pumpAndSettle();
    expect(find.text('修改网络报修'), findsNothing);
    expect(store.book.hidden, contains('repair:p1'));

    // 藏错了：最下面「已隐藏」里能找回来。
    await tester.scrollUntilVisible(find.text('已隐藏 1 项'), 200, scrollable: find.byType(Scrollable).first);
    // 等提示条收了，再拖到底。
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已隐藏 1 项'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复显示'));
    await tester.pumpAndSettle();
    expect(store.book.hidden, isEmpty);
    expect(find.text('已隐藏 1 项'), findsNothing);
  });

  testWidgets('没登录：要登录的合成一行，不写加载失败；真出错的才写失败与重试', (tester) async {
    SourceState failed(String id, Object error) => SourceState(source: id, status: SourceStatus.failed, error: error);
    final url = Uri.parse('https://example.invalid/');
    final expired = SessionExpired(portalSystem, url, url);
    await _show(tester, AgendaSourceNotes(sources: [
      failed(AgendaSource.exams, expired),
      failed(AgendaSource.evaluation, expired),
      failed(AgendaSource.obe, expired),
      failed(AgendaSource.bookings, const FormatException('预约不是数组')),
    ]));
    expect(find.text('登录后可见：考试、评教、作业'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('待办页：输入条添加；详情里改截止、删除', (tester) async {
    final store = await _show(tester, const TodosPage(), book: const AgendaBook());
    await tester.enterText(find.byType(TextField), '交实验报告');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('添加待办').last);
    await tester.pumpAndSettle();
    expect(store.book.todos.values.single.title, '交实验报告');
    expect(find.text('无截止'), findsOneWidget);

    await tester.tap(find.text('交实验报告'));
    await tester.pumpAndSettle();
    await _shot(tester, 'todo-sheet');
    await tester.tap(find.text('截止'));
    await tester.pumpAndSettle();
    await _shot(tester, 'due');
    await tester.tap(find.text('${_today.day}').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成').last);
    await tester.pumpAndSettle();
    expect(store.book.todos.values.single.due!.date, _today);

    if (find.text('删除').evaluate().isEmpty) {
      await tester.tap(find.text('交实验报告').first);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(store.book.todos, isEmpty);
  });

  testWidgets('待办详情：原文与课程都在；下次课前按课表算', (tester) async {
    await _show(tester, const TodosPage());
    await tester.tap(find.text('计量经济学作业'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第八章习题'), findsOneWidget);
    await _shot(tester, 'todo-sheet-quote');
    await tester.tap(find.text('截止'));
    await tester.pumpAndSettle();
    expect(find.text('下次课前'), findsOneWidget);
    await _shot(tester, 'due-course');
  });

  for (final brightness in Brightness.values) {
    testWidgets('日程页：课、考试、预约、自己加的都在（${brightness.name}）', (tester) async {
      await _show(tester, const TimetablePage(), brightness: brightness);
      expect(find.text('网络与通信'), findsWidgets);
      expect(find.text('学术英语写作'), findsWidgets);
      expect(find.text('小组讨论'), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(find.text('立德楼研讨室305'), findsOneWidget);
      await _shot(tester, 'week-${brightness.name}');
    });

    testWidgets('日程页：今天展开着，当天截止的在里面（${brightness.name}）', (tester) async {
      await _show(tester, const TimetablePage(), brightness: brightness, evaluationDays: 0);
      expect(find.text('提交班级信息表'), findsOneWidget);
      expect(find.text('完成 3 门课的评教'), findsOneWidget);
      await _shot(tester, 'day-${brightness.name}');
    });
  }

  testWidgets('迷你应用给课加的标签，三栏里、展开以后都看得见；别的日程不包', (tester) async {
    final kernel = Kernel();
    final host = JsHost();
    addTearDown(host.dispose);
    // 没写 flex：原来的课块仍要给下面的标签让出地方。
    String mark(String point) => '''
wrap('$point', (l, Original) => l.name === '网络与通信'
  ? h('Stack', { gap: 'xs' }, h(Original), h('Badge', { text: '缺 2 ' + l.weekday + ' ' + l.fromPeriod + '-' + l.toPeriod }))
  : h(Original));''';
    await tester.runAsync(() => kernel.install(JsPlugin(
          id: 'demo',
          source: mark('agenda.lesson@1'),
          codecs: const {},
          host: host,
          wraps: miniAppWrapPoints,
        )));
    await _show(tester, const TimetablePage(), kernel: kernel);
    final badge = find.textContaining('缺 2 ');
    // 电脑忙时第一次画可能超过每段的时限，先画原来的；画界面那份重新起好后会补上。
    for (var i = 0; i < 50 && badge.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
    expect(badge, findsWidgets);
    await _shot(tester, 'week-plugin');
    final block = find.ancestor(of: badge.first, matching: find.byType(PluginWrap<LessonProps>)).first;
    expect(tester.getRect(block).contains(tester.getRect(badge.first).bottomRight), isTrue);
    expect(find.ancestor(of: find.text('小组讨论'), matching: find.byType(PluginWrap<LessonProps>)), findsNothing);
    await _revealAndTap(tester, find.descendant(of: find.byType(DayRow), matching: find.text('${addDays(_monday, 1).day}')));
    await tester.pumpAndSettle();
    expect(badge, findsWidgets);
    await _shot(tester, 'day-plugin');
  });

  for (final brightness in Brightness.values) {
    testWidgets('往课、日程、待办里面放东西，不挤出去（${brightness.name}）', (tester) async {
      await installFills(tester);
      await _show(tester, const TimetablePage(), brightness: brightness);
      expect(find.text('网络与通信'), findsWidgets);
      await expectFills(tester, 'week-${brightness.name}');
      await _revealAndTap(tester, find.descendant(of: find.byType(DayRow), matching: find.text('${addDays(_monday, 4).day}')));
      await tester.pumpAndSettle();
      await expectFills(tester, 'day-${brightness.name}');
      await _show(tester, const TodosPage(), brightness: brightness);
      await expectFills(tester, 'todos-${brightness.name}');
    });
  }

  testWidgets('改原来写着的：换教室、变淡、划掉、换颜色；整个重画的点开还是原来的详情', (tester) async {
    await installFills(tester, source: '''
wrap('agenda.lesson@1', (l, Original) => l.name === '网络与通信'
  ? h(Original, Object.assign({}, l, { room: '立德 0302', dimmed: true, struck: true }))
  : l.name === '数据库系统'
    ? h('Box', { bg: l.color, radius: 'inner', pad: 'xs', onPress: { \$h: -1 } }, h('Text', { text: '重画 ' + l.name }))
    : h(Original, Object.assign({}, l, { color: 'course1' })));
wrap('agenda.event@1', (e, Original) => h(Original, { title: '改了标题' }));
wrap('agenda.todo@1', (t, Original) => h(Original, { title: '改了：' + t.title }));''');
    await _show(tester, const TimetablePage());
    expect(find.textContaining('立德 0302', findRichText: true), findsWidgets);
    expect(find.text('改了标题'), findsWidgets);
    final name = tester.widget<Text>(find.text('网络与通信').first);
    expect(name.style!.decoration, TextDecoration.lineThrough);
    await shotFills(tester, 'week-edits');
    await _revealAndTap(tester, find.text('重画 数据库系统'));
    await tester.pumpAndSettle();
    expect(find.text('教学班'), findsOneWidget, reason: '开的是 App 的课程详情');
    await tester.tapAt(const Offset(195, 20));
    await tester.pumpAndSettle();
    await _show(tester, const TodosPage());
    expect(find.text('改了：提交班级信息表'), findsOneWidget);
  });

  testWidgets('缺勤记录：课程详情里加一行，点开是应用自己的页面，记下后格子上标出，删除先确认', (tester) async {
    final kernel = Kernel();
    final host = JsHost();
    var store = <String, Object?>{};
    Capability cap(String name, Object? Function(String caller, Map<String, Object?> a) run) => Capability(
        name: name, version: 1, consequence: Consequence.read, scope: 'store', description: '', run: (c, a) async => run(c.id, a));
    final registry = CapabilityRegistry([
      cap('store.get', (_, a) => store[a['key']]),
      cap('store.set', (caller, a) {
        store = {...store, a['key']! as String: a['value']};
        CallerStores.changes.add((caller, store));
        return null;
      }),
    ]);
    addTearDown(() {
      MiniAppHosts.stopAll();
      host.dispose();
    });
    await tester.runAsync(() async => kernel.install(MiniAppPlugin(
          app: absencesApp,
          manifest: (await loadMiniAppManifest(absencesApp))!,
          code: () => loadMiniAppCode(absencesApp),
          snapshot: () async => store,
          host: host,
          points: miniAppWrapPoints,
          codecs: const {},
          send: (_) async => fail('有界面时不走后台'),
          open: (app, context) => MiniAppHosts.open(app, registry, context),
        )));
    await _show(tester, const TimetablePage(), kernel: kernel);

    Future<void> run(bool Function() ok, String reason) async {
      for (var i = 0; i < 200 && !ok(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(ok(), isTrue, reason: reason);
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    bool see(String text) => find.textContaining(text).evaluate().isNotEmpty;

    await _revealAndTap(tester, find.text('数据库系统'));
    await tester.pumpAndSettle();
    await run(() => see('0 次'), '课程详情里的一行');
    await _shot(tester, 'absences-detail');
    await tester.tap(find.text('缺勤'));
    await run(() => see('暂无缺勤记录'), '应用的页面压在课程详情上');
    await _shot(tester, 'absences-page');
    await tester.tap(find.textContaining('记录 '));
    await run(() => !see('暂无缺勤记录'), '记下了一条');
    expect((store['absences']! as List).single, containsPair('name', '数据库系统'));
    await _shot(tester, 'absences-added');

    // 退回去：详情里跟着变，应用的那份放掉。
    await tester.binding.handlePopRoute();
    await run(() => see('1 次'), '课程详情里的次数跟着变');
    await _shot(tester, 'absences-after');

    // 再点开，删除要确认。
    await tester.tap(find.text('缺勤'));
    await run(() => see('缺勤记录'), '再次打开');
    await tester.tap(find.byType(RucListRow).last);
    await run(() => see('删除缺勤记录'), '应用的确认框');
    await _shot(tester, 'absences-confirm');
    await tester.tap(find.text('删除'));
    await run(() => see('暂无缺勤记录'), '删掉了');
    expect(store['absences'], isEmpty);
    await tester.tap(find.textContaining('记录 '));
    await run(() => !see('暂无缺勤记录'), '再记一条');
    await tester.binding.handlePopRoute();
    await run(() => see('1 次'), '');

    // 关掉详情，格子上标着。
    await tester.tapAt(const Offset(195, 20));
    await run(() => !see('教学班'), '');
    expect(see('缺 1 次'), isTrue);
    await _shot(tester, 'absences-grid');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  });

  testWidgets('制作时在后台看真的日程页：没出现算不通过，点应用加的按钮，记下后格子上出现；正在用的 App 不变', (tester) async {
    final kept = await _show(tester, const TimetablePage(), kernel: Kernel());
    final app = ProviderScope.containerOf(tester.element(find.byType(TimetablePage)));
    final before = kept.book;
    late MiniStudio studio;
    late MiniPreview preview;
    final registry = CapabilityRegistry(storeCapabilities(CallerStores(() async => Directory.systemTemp)));
    String asset(String name) => File('assets/miniapp/$name').readAsStringSync();
    await tester.runAsync(() async {
      studio = await MiniStudio.start(
        shell: asset('shell.js'),
        runtime: asset('runtime.js'),
        sandbox: StudioSandbox(registry, appId: 'check'),
        app: MemoryMount('/app', {
          'app.json': '{"id": "absences", "name": "缺勤记录", "icon": "event", "description": "演示", "scopes": ["store"]}',
          'App.tsx': File('miniapps/examples/absences/App.tsx').readAsStringSync(),
        }),
        sdk: (jsonDecode(asset('sdk.json')) as Map).cast<String, String>(),
      );
      preview = MiniPreview(sandbox: StudioSandbox(registry, appId: 'absences'), runtime: () async => asset('runtime.js'))
        ..held = true;
    });
    final devtool = studio.devtool = MiniDevtool(preview, open: (code) async => preview.put(code))
      ..pages = (kernel) => pageTrialContainer(app, kernel);

    Future<T> live<T extends Object>(Future<T> Function() run) async {
      T? out;
      await tester.runAsync(() async => unawaited(run().then((r) => out = r)));
      for (var i = 0; i < 3000 && out == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(out, isNotNull, reason: '没有做完');
      return out!;
    }

    Future<ShellResult> exec(String command) => live(() => studio.exec(command));

    final check = await exec('rucgo check');
    expect(check.exitCode, 0, reason: check.text);

    final none = await exec('rucgo page agenda.lesson@1');
    expect(none.exitCode, isNot(0), reason: none.text);
    expect(none.text, allOf(contains('一处都没有出现'), contains('拿到的数据是')));

    expect(await live(devtool.unseen), [contains('agenda.lesson@1：')], reason: '交付前挡下没见过的');

    final detail = await exec('rucgo page agenda.lesson.detail@1 --shot');
    expect(detail.exitCode, 0, reason: detail.text);
    expect(detail.stdout, allOf(contains('应用加的出现在 1 处'), contains('1. Row「缺勤」')));
    void save(String name) {
      final shot = devtool.takeShots().single;
      if (Platform.environment['AGENDA_SHOTS'] case final dir?) File('$dir/$name.jpg').writeAsBytesSync(shot);
    }

    save('trial-detail');

    final tapped = await exec('rucgo page agenda.lesson.detail@1 --tap 1');
    expect(tapped.exitCode, 0, reason: tapped.text);
    expect(tapped.stdout, allOf(contains('应用在 App 页面上打开了'), contains('暂无缺勤记录')));
    final add = RegExp(r'记录 .*#(\d+)').firstMatch(tapped.stdout)!.group(1);
    final added = await exec('rucgo tap $add');
    expect(added.exitCode, 0, reason: added.text);

    final seen = await exec('rucgo page agenda.lesson@1 --shot');
    expect(seen.exitCode, 0, reason: seen.text);
    expect(seen.stdout, contains('缺 1 次'));
    save('trial-grid');
    expect(await live(devtool.unseen), isEmpty);

    expect(find.textContaining('缺 1 次'), findsNothing, reason: '正在用的 App 里没有');
    expect(identical(kept.book, before), isTrue);
    expect((await exec('rucgo page nope@1')).text, contains('应用没有改 nope@1'));
    await tester.runAsync(() async {
      preview.dispose();
      studio.dispose();
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('课程详情里直接加待办，截止是下次课前', (tester) async {
    final store = await _show(tester, const TimetablePage(), book: const AgendaBook());
    await _revealAndTap(tester, find.text('数据库系统'));
    await tester.pumpAndSettle();
    await _shot(tester, 'course');
    await tester.enterText(find.byType(TextField).last, '交第三次作业');
    await tester.pump();
    // 没存下来：原因写在面板里，写的还在。
    store.failSaves = 1;
    await tester.tap(find.byTooltip('添加待办'));
    await tester.pumpAndSettle();
    expect(store.book.todos, isEmpty);
    expect(find.textContaining('未能保存'), findsOneWidget);
    // 连点两下只加一条。
    await tester.tap(find.byTooltip('添加待办'));
    await tester.tap(find.byTooltip('添加待办'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未能保存'), findsNothing);
    final todo = store.book.todos.values.single;
    expect(todo.about.single.to, courseId('数据库系统01班'));
    expect(todo.due!.anchor!.to, courseId('数据库系统01班'));
    expect(todo.due!.at, isNotNull);
    await _shot(tester, 'course-added');
  });

  testWidgets('添加自己的日程', (tester) async {
    final store = await _show(tester, Builder(
      builder: (context) => Center(
        child: TextButton(onPressed: () => EventEditor.add(context, _today), child: const Text('开')),
      ),
    ), book: const AgendaBook());
    await tester.tap(find.text('开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '小组讨论');
    await tester.pump();
    await _shot(tester, 'add-event');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(store.book.events, hasLength(1));
  });

  testWidgets('日程写到一半关掉：再打开还在；存好以后不留', (tester) async {
    final store = await _show(tester, Builder(
      builder: (context) => Center(
        child: TextButton(onPressed: () => EventEditor.add(context, _today), child: const Text('开')),
      ),
    ), book: const AgendaBook());
    Future<void> open() async {
      await tester.tap(find.text('开'));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.enterText(find.byType(TextField).first, '小组讨论');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(store.book.events, isEmpty);

    await open();
    expect(find.text('小组讨论'), findsOneWidget);
    // 没存下来：原因写在面板里，写的还在。
    store.failSaves = 1;
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(store.book.events, isEmpty);
    expect(find.text('小组讨论'), findsOneWidget);
    expect(find.descendant(of: find.byType(EventEditor), matching: find.textContaining('未能保存')), findsOneWidget);
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(store.book.events, hasLength(1));

    await open();
    expect(find.text('小组讨论'), findsNothing);
  });

  testWidgets('日程草稿：换一天再添加，标题接着用，日子照这次点的；「继续编辑」才照上次的', (tester) async {
    var day = _today;
    final other = _today.add(const Duration(days: 7));
    final store = await _show(tester, Builder(
      builder: (context) => Center(
        child: TextButton(onPressed: () => EventEditor.add(context, day), child: const Text('开')),
      ),
    ), book: const AgendaBook());
    Future<void> write() async {
      await tester.tap(find.text('开'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '小组讨论');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
    }

    await write();
    day = other;
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(dateOf(store.book.events.values.single.single!.start), dateOf(_today));

    day = _today;
    await write();
    await tester.pumpAndSettle(const Duration(seconds: 5));
    day = other;
    await tester.tap(find.text('开'));
    await tester.pumpAndSettle();
    expect(find.text('小组讨论'), findsOneWidget);
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(dateOf(store.book.events.values.last.single!.start), dateOf(other));
  });

  testWidgets('自己加的单次日程：点「删除」直接删，能撤销', (tester) async {
    final store = await _show(tester, const TimetablePage());
    await _revealAndTap(tester, find.text('小组讨论'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('删除'));
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(store.book.events, isEmpty);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(store.book.events, hasLength(1));
  });

  Widget opener() => Builder(
        builder: (context) => Center(
          child: TextButton(onPressed: () => EventEditor.add(context, _today), child: const Text('开')),
        ),
      );

  /// 点列表或面板里写着 [text] 的一行。
  Future<void> tap(WidgetTester tester, String text) async {
    final it = find.text(text).last;
    await tester.ensureVisible(it);
    await tester.pumpAndSettle();
    await tester.tap(it);
    await tester.pumpAndSettle();
  }

  for (final brightness in Brightness.values) {
    testWidgets('添加单周重复的日程，默认到学期末、放假跳过（${brightness.name}）', (tester) async {
      final store = await _show(tester, opener(), book: const AgendaBook(), brightness: brightness);
      await tap(tester, '开');
      await tester.enterText(find.byType(TextField).first, '英语角');
      await tester.pump();
      expect(find.text('不重复'), findsOneWidget);
      await tap(tester, '重复');
      await _shot(tester, 'repeat-none-${brightness.name}');
      await tap(tester, '每周');
      await tap(tester, '周次');
      await _shot(tester, 'repeat-weeks-${brightness.name}');
      await tap(tester, '单周');
      await _shot(tester, 'repeat-weekly-${brightness.name}');
      expect(find.text('学期末'), findsOneWidget);
      await tap(tester, '完成');
      final day = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][_today.weekday - 1];
      expect(find.text('单周$day，到学期末'), findsOneWidget);
      await _shot(tester, 'repeat-editor-${brightness.name}');
      await tap(tester, '添加');
      final series = store.book.events.values.single.series!;
      expect(series.segments.single.skipHolidays, isTrue);
      expect(series.until, addDays(_monday, 20));
      // 这周是第 16 周，双周。
      expect(series.segments.single.from, addDays(_today, 7));
      expect(series.between(_monday, addDays(_monday, 27)), hasLength(1));
    });
  }

  /// 从今天起每周这一天的组会。
  AgendaBook meeting() => const AgendaBook().apply([
        AddEvent(
          SingleEvent(
              title: '组会',
              place: '立德楼 1021',
              start: _today.add(const Duration(hours: 15)),
              end: _today.add(const Duration(hours: 16))),
          repeat: WeeklyRepeat(start: _today, weekdays: {_today.weekday}),
        ),
      ], now: DateTime.now(), starts: (_) => const []).book;

  Widget opened(AgendaEvent event) => Builder(
        builder: (context) => Center(
          child: TextButton(
              onPressed: () => showRucSheet<void>(context: context, builder: (_) => EventSheet(event: event)),
              child: const Text('开')),
        ),
      );

  testWidgets('重复日程：改名问哪几次，删除也问，都能撤销', (tester) async {
    final book = meeting();
    List<AgendaEvent> all(AgendaBook b) =>
        [for (final e in b.events.values) ...e.between(_today, addDays(_today, 20))];
    final store = await _show(tester, opened(all(book)[1]), book: book);
    await tap(tester, '开');
    expect(find.textContaining('每周'), findsOneWidget);
    await _shot(tester, 'repeat-view');
    await tap(tester, '编辑日程');
    await tester.enterText(find.byType(TextField).first, '例会');
    await tester.pump();
    await tap(tester, '保存');
    expect(find.text('修改重复日程'), findsOneWidget);
    await _shot(tester, 'repeat-scope');
    await tap(tester, '此次及以后');
    expect([for (final e in all(store.book)) e.title], ['组会', '例会', '例会']);
    await _shot(tester, 'repeat-saved');
    await tap(tester, '撤销');
    expect([for (final e in all(store.book)) e.title], ['组会', '组会', '组会']);

    await tap(tester, '开');
    await tap(tester, '删除');
    await tap(tester, '仅此次');
    expect(all(store.book), hasLength(2));
  });

  testWidgets('重复日程改规则：没有「仅此次」；改成不重复只留这一次', (tester) async {
    final book = meeting();
    final store = await _show(tester, opened(book.events.values.single.between(_today, _today).single), book: book);
    await tap(tester, '开');
    await tap(tester, '编辑日程');
    await tap(tester, '重复');
    await tap(tester, '不重复');
    await tap(tester, '完成');
    await tap(tester, '保存');
    expect(find.text('仅此次'), findsNothing);
    await tap(tester, '全部');
    expect(store.book.events.values.single.single!.title, '组会');
  });

  testWidgets('待办设成每次课前：截止由课定，跳过本次、完成都说下次，删除后不再出现', (tester) async {
    final store = await _show(tester, const TodosPage(),
        book: const AgendaBook().apply([
          AddTodo('预习', about: [AgendaLink(to: courseId('数据库系统01班'), title: '数据库系统')]),
        ], now: DateTime.now(), starts: (_) => const []).book);
    PersonalTodo stored() => store.book.todoOf('personal:1')!;
    await tap(tester, '预习');
    await tap(tester, '重复');
    await _shot(tester, 'repeat-todo-none');
    await tap(tester, '完成后隔几天');
    await _shot(tester, 'repeat-todo-after');
    await tap(tester, '每次课前');
    await tap(tester, '完成');
    expect(stored().series!.repeat, isA<BeforeEach>());
    expect(find.text('跳过本次'), findsOneWidget);
    await _shot(tester, 'repeat-todo');
    final first = stored().series!.due!;
    await tap(tester, '跳过本次');
    expect(stored().series!.due!.isAfter(first), isTrue);
    expect(find.textContaining('已跳过，下次'), findsOneWidget);
    expect(find.textContaining('每次课前，'), findsOneWidget);
    await _shot(tester, 'repeat-todos');

    await tap(tester, '预习');
    await tester.enterText(find.byType(TextField).last, '预习下一章');
    await tap(tester, '重复');
    await tap(tester, '每周');
    await tap(tester, '完成');
    expect(stored().series!.repeat, isA<ByCalendar>());
    await tap(tester, '标为完成');
    expect(find.textContaining('已完成，下次'), findsOneWidget);
    expect((stored().title, stored().series!.history.where((h) => h.done).length), ('预习下一章', 1));
    await _shot(tester, 'repeat-todos-weekly');
  });

  testWidgets('考试取不到：别的照常，说明取不到的是考试', (tester) async {
    await _show(tester, const TimetablePage(), examsFail: true);
    expect(find.text('网络与通信'), findsWidgets);
    expect(find.textContaining('考试安排加载失败'), findsOneWidget);
    await _shot(tester, 'exams-failed');
  });

  void clipboard(WidgetTester tester, String? text) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async => switch (call.method) {
              'Clipboard.getData' when text != null => {'text': text},
              'Clipboard.hasStrings' => {'value': text != null},
              _ => null,
            });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  /// 有动画一直在走（扫光、Remi），等不到静止，按时间往前推。
  Future<void> run(WidgetTester tester, [int ms = 900]) async {
    for (var i = 0; i < ms ~/ 50; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// 点进输入框，点「粘贴」，再按 ↑。
  Future<void> paste(WidgetTester tester) async {
    await tester.tap(find.byType(TextField));
    await run(tester);
    await tester.tap(find.byTooltip('粘贴'));
    await run(tester);
    await tester.tap(find.bySemanticsLabel('添加待办').last);
  }

  const message = '【数据库】实验报告周五晚 10 点前发给课代表，文件名写学号和姓名。\n另外下次上课前把分组名单填到共享表格里。收到请回复';
  String reply() => '{"items":['
      '{"kind":"todo","title":"提交数据库实验报告","due":"${_date(addDays(_monday, 11))} 22:00","next_class":false,"course":"数据库系统","quote":"实验报告周五晚 10 点前发给课代表"},'
      '{"kind":"todo","title":"填写分组名单","due":null,"next_class":true,"course":"数据库系统","quote":"下次上课前把分组名单填到共享表格里"},'
      '{"kind":"todo","title":"回复收到","due":null,"next_class":false,"course":null,"quote":"收到请回复"}]}';

  testWidgets('粘贴一段群消息：先给看，改、取消勾选以后再添加，能一起撤销', (tester) async {
    clipboard(tester, message);
    final model = ScriptedModel([
      [TextDelta(reply()), done],
    ])
      ..hold = Completer<void>()
      ..holdWhen = (d) => d is TextDelta;
    final store = await _show(tester, const TodosPage(), book: const AgendaBook(), model: model);
    await _shot(tester, 'paste-bar');
    // 剪贴板里有字，点进输入框才出现「粘贴」。
    expect(find.byTooltip('粘贴'), findsNothing);
    await tester.tap(find.byType(TextField));
    await run(tester);
    await _shot(tester, 'paste-focus');
    await tester.tap(find.byTooltip('粘贴'));
    await run(tester);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, message);
    expect(model.requests, isEmpty);
    await _shot(tester, 'paste-filled');
    await tester.tap(find.bySemanticsLabel('添加待办').last);
    await run(tester);
    expect(find.text('正在整理'), findsOneWidget);
    await _shot(tester, 'paste-busy');
    model.hold!.complete();
    await run(tester);
    expect(find.text('3 项'), findsOneWidget);
    expect(find.text('添加 3 项'), findsOneWidget);
    expect(find.textContaining('下次课前'), findsOneWidget);
    expect(store.book.todos, isEmpty);
    await _shot(tester, 'paste-found');
    // 课程名单与原文都给了模型。
    expect(model.requests.single.last.content, allOf(contains('计量经济学'), contains('分组名单')));

    await tester.tap(find.bySemanticsLabel('选择').last);
    await tester.tap(find.text('提交数据库实验报告'));
    await run(tester);
    await _shot(tester, 'paste-edit');
    expect(find.text('实验报告周五晚 10 点前发给课代表'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '交实验报告');
    await tester.tap(find.text('完成').last);
    await run(tester);
    expect(find.text('添加 2 项'), findsOneWidget);
    await tester.tap(find.text('添加 2 项'));
    await run(tester);

    final [report, group] = store.book.todos.values.toList();
    expect(report.title, '交实验报告');
    expect(report.origin!.kind, 'text');
    expect(report.origin!.quote, '实验报告周五晚 10 点前发给课代表');
    expect(report.about.single.to, courseId('数据库系统01班'));
    expect(group.due!.anchor!.to, courseId('数据库系统01班'));
    expect(find.text('已添加 2 项'), findsOneWidget);
    await _shot(tester, 'paste-added');
    final field = tester.widget<TextField>(find.byType(TextField)).controller!;
    expect(field.text, isEmpty);
    await tester.tap(find.text('撤销'));
    await run(tester);
    expect(store.book.todos, isEmpty);
    // 粘贴来的不用再找一遍。
    expect(field.text, message);
  });

  testWidgets('一段话里有待办也有日程：各存各的，换类别按新的重读，存失败的留着重试，一起撤销', (tester) async {
    clipboard(tester, message);
    final day = _date(addDays(_monday, 3));
    final model = ScriptedModel([
      [
        TextDelta('{"items":['
            '{"kind":"event","title":"数据库讲座","course":"数据库系统","quote":"周四下午两点明德楼有讲座","start":"$day 14:00","end":"$day 15:30","place":"明德主楼 0201"},'
            '{"kind":"todo","title":"班会","quote":"周四晚七点开班会","due":"$day 19:00","next_class":false},'
            '{"kind":"event","title":"组会","quote":"下周开组会"}]}'),
        done,
      ],
      [
        TextDelta('{"items":[{"kind":"event","title":"班会","start":"$day 19:00","end":null,"place":"明德法学楼 0302"}]}'),
        done,
      ],
    ]);
    final store = await _show(tester, const TodosPage(), book: const AgendaBook(), model: model);
    await paste(tester);
    await run(tester);
    // 没说时间的日程勾不上。
    expect(find.text('添加 2 项'), findsOneWidget);
    expect(find.text('未设置时间'), findsOneWidget);
    await _shot(tester, 'intake-mixed');

    await tester.tap(find.text('班会'));
    await run(tester);
    await tester.tap(find.text('类别'));
    await run(tester);
    await _shot(tester, 'intake-kind');
    await tester.tap(find.text('日程').last);
    await run(tester);
    // 只拿这一件的原文按日程再问一次，补上地点。
    expect(model.requests, hasLength(2));
    expect(model.requests.last.last.content, allOf(contains('周四晚七点开班会'), isNot(contains('分组名单'))));
    expect(find.text('明德法学楼 0302'), findsOneWidget);
    await _shot(tester, 'intake-event');
    await tester.tap(find.text('完成').last);
    await run(tester);

    store.failSaves = 1;
    await tester.tap(find.text('添加 2 项'));
    await run(tester);
    expect(store.book.events, hasLength(1));
    expect(find.textContaining('未能保存'), findsOneWidget);
    expect(find.text('已添加'), findsOneWidget);
    await _shot(tester, 'intake-failed');
    await tester.tap(find.text('添加 1 项'));
    await run(tester);
    final events = store.book.events.values.toList();
    expect({for (final e in events) (e.single!.title, e.single!.place)},
        {('数据库讲座', '明德主楼 0201'), ('班会', '明德法学楼 0302')});
    expect(store.book.todos, isEmpty);
    expect(find.text('已添加 2 项'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await run(tester);
    expect(store.book.events, isEmpty);
  });

  testWidgets('要交材料的单独归一种：核对后在待办页占一行，点开就是提交页', (tester) async {
    clipboard(tester, '【数据库】实验报告周五晚 10 点前发到 homework@example.edu.cn，PDF，命名学号-姓名-实验报告。\n下次上课前填分组名单');
    final model = ScriptedModel([
      [
        TextDelta('{"items":['
            '{"kind":"handin","title":"数据库实验报告","course":"数据库系统","quote":"实验报告周五晚 10 点前发到 homework@example.edu.cn，PDF，命名学号-姓名-实验报告",'
            '"due":"${_date(addDays(_monday, 11))} 22:00","next_class":false,"to":[{"address":"homework@example.edu.cn","name":null}],'
            '"files":[{"name":"实验报告","formats":["PDF"],"rename":"{学号}-{姓名}-实验报告"}]},'
            '{"kind":"todo","title":"填写分组名单","course":"数据库系统","quote":"下次上课前填分组名单","due":null,"next_class":true}]}'),
        done,
      ],
    ]);
    final store = await _show(tester, const TodosPage(), book: const AgendaBook(), model: model);
    await paste(tester);
    await run(tester);
    await _shot(tester, 'handin-found');
    await tester.tap(find.text('数据库实验报告'));
    await run(tester);
    expect(find.text('交材料'), findsWidgets);
    expect(find.text('homework@example.edu.cn'), findsOneWidget);
    expect(find.text('学号-姓名-实验报告'), findsOneWidget);
    await _shot(tester, 'handin-review');
    await tester.tap(find.text('完成').last);
    await run(tester);
    await tester.tap(find.text('添加 2 项'));
    await run(tester);

    expect(store.book.todos.values.single.title, '填写分组名单');
    expect(_handins.book.handins.values.single.need.to.single.address, 'homework@example.edu.cn');
    // 等「已添加」的提示收起。
    await run(tester, 8000);
    expect(find.textContaining('已添加'), findsNothing);
    await _shot(tester, 'handin-todos');
    await tester.tap(find.text('去提交'));
    await run(tester, 1500);
    expect(find.byType(HandinPage), findsOneWidget);
    await _shot(tester, 'handin-page');
  });

  testWidgets('核对时换课程：下次课前跟着换到那门课', (tester) async {
    clipboard(tester, message);
    final model = ScriptedModel([
      [const TextDelta('{"items":[{"kind":"todo","title":"交作业","course":"数据库系统","next_class":true}]}'), done],
    ]);
    final store = await _show(tester, const TodosPage(), book: const AgendaBook(), model: model);
    await paste(tester);
    await run(tester);
    await tester.tap(find.text('交作业'));
    await run(tester);
    await tester.tap(find.text('课程'));
    await run(tester);
    await _shot(tester, 'intake-course');
    await tester.tap(find.text('计量经济学').last);
    await run(tester);
    await tester.tap(find.text('完成').last);
    await run(tester);
    await tester.tap(find.text('添加 1 项'));
    await run(tester);
    final todo = store.book.todos.values.single;
    expect((todo.about.single.to, todo.due!.anchor!.to), (courseId('计量经济学01班'), courseId('计量经济学01班')));
  });

  testWidgets('没设模型：本地认出截止，写了哪门课的下次课前也认，可以改回原文', (tester) async {
    final store = await _show(tester, const TodosPage(), book: const AgendaBook());
    Future<void> add(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await run(tester);
      await tester.tap(find.bySemanticsLabel('添加待办').last);
      await run(tester);
    }

    await add('后天晚上8点前交报告');
    expect(find.text('已整理'), findsOneWidget);
    await _shot(tester, 'quick-due');
    await add('明天会更好读后感');
    await tester.tap(find.text('改回原文'));
    await run(tester);
    await add('下次课前预习数据库系统');
    await add('下次课前看第三章');
    expect(find.text('已添加'), findsOneWidget);
    await add('买菜，还有打印讲义');
    final [report, plain, preview, unknown, several] = store.book.todos.values.toList();
    expect((report.title, report.due!.at), ('交报告', addDays(_today, 2).add(const Duration(hours: 20))));
    expect(report.origin!.quote, '后天晚上8点前交报告');
    expect((plain.title, plain.due, plain.origin), ('明天会更好读后感', null, null));
    expect((preview.title, preview.due!.anchor!.to), ('预习数据库系统', courseId('数据库系统01班')));
    // 没说哪门课，算不出，照原话留着。
    expect((unknown.title, unknown.due), ('下次课前看第三章', null));
    expect(several.title, '买菜，还有打印讲义');
  });

  group('一件事进了列表再整理', () {
    const said = '后天晚上10点前把数据库那个实验报告交了';
    final tidied = '{"items":[{"kind":"todo","title":"提交数据库实验报告","course":"数据库系统",'
        '"due":"${_date(addDays(_today, 2))} 22:00","quote":"$said"}]}';

    Future<(_Store, ScriptedModel)> add(WidgetTester tester, String text, String reply, {bool wait = false}) async {
      final model = ScriptedModel([
        [TextDelta(reply), done],
      ]);
      if (wait) model.hold = Completer<void>();
      final store = await _show(tester, const TodosPage(), book: const AgendaBook(), model: model);
      await tester.enterText(find.byType(TextField), text);
      await run(tester);
      if (wait) await _shot(tester, 'tidy-typed');
      await tester.tap(find.bySemanticsLabel('添加待办').last);
      await run(tester);
      return (store, model);
    }

    testWidgets('马上在列表里，整理好就地换上，能改回原文', (tester) async {
      final (store, model) = await add(tester, said, tidied, wait: true);
      expect(store.book.todos.values.single.due!.at, addDays(_today, 2).add(const Duration(hours: 22)));
      expect(find.text('已添加'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
      await _shot(tester, 'tidy-busy');
      model.hold!.complete();
      await run(tester);
      final todo = store.book.todos.values.single;
      expect((todo.title, todo.about.single.title, todo.origin!.quote), ('提交数据库实验报告', '数据库系统', said));
      expect(find.text('提交数据库实验报告'), findsOneWidget);
      expect(find.text('已整理'), findsOneWidget);
      await _shot(tester, 'tidy-done');
      await tester.tap(find.text('改回原文'));
      await run(tester);
      final back = store.book.todos.values.single;
      expect((back.id, back.title, back.due, back.about.length, back.origin), (todo.id, said, null, 0, null));
    });

    testWidgets('整理途中撤销了添加：不会再冒出来，写的回到输入框', (tester) async {
      final (store, model) = await add(tester, said, tidied, wait: true);
      await tester.tap(find.text('撤销'));
      await run(tester);
      model.hold!.complete();
      await run(tester);
      expect(store.book.todos, isEmpty);
      expect(find.text('已整理'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, said);
    });

    testWidgets('整理途中改了名字：以用户改的为准', (tester) async {
      final (store, model) = await add(tester, '交报告', tidied, wait: true);
      await tester.tap(find.text('交报告'));
      await run(tester);
      await tester.enterText(find.byType(TextField).last, '交读书报告');
      await tester.tapAt(const Offset(200, 40));
      await run(tester);
      model.hold!.complete();
      await run(tester);
      expect(store.book.todos.values.single.title, '交读书报告');
    });

    testWidgets('整理途中开着详情：名字跟着换，关上不会写回旧的', (tester) async {
      final (store, model) = await add(tester, '交报告', tidied, wait: true);
      await tester.tap(find.text('交报告'));
      await run(tester);
      model.hold!.complete();
      await run(tester);
      expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, '提交数据库实验报告');
      await tester.tapAt(const Offset(200, 40));
      await run(tester);
      expect(store.book.todos.values.single.title, '提交数据库实验报告');
    });

    testWidgets('整理不成、没什么可整理的：保持原样，不打扰', (tester) async {
      var (store, _) = await add(tester, '买牛奶', '抱歉');
      expect((store.book.todos.values.single.title, store.book.todos.values.single.origin), ('买牛奶', null));
      expect(find.text('已添加'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      (store, _) = await add(tester, '买牛奶', '{"items":[{"kind":"todo","title":"买牛奶"}]}');
      expect(store.book.todos.values.single.origin, null);
      expect(find.text('已添加'), findsOneWidget);
    });

    testWidgets('写在一句里的两件：就地拆开，一起改回', (tester) async {
      final (store, _) = await add(tester, '交报告再去还书',
          '{"items":[{"kind":"todo","title":"交报告"},{"kind":"todo","title":"还书"}]}');
      expect([for (final t in store.book.todos.values) t.title], ['交报告', '还书']);
      expect(find.text('已整理成 2 项'), findsOneWidget);
      await tester.tap(find.text('改回原文'));
      await run(tester);
      expect(store.book.todos.values.single.title, '交报告再去还书');
    });
  });

  testWidgets('语音：轻点开始录，说完填进输入框，不直接添加', (tester) async {
    _said = '明天下午三点前交实验报告，还有周五之前把书还了';
    final store = await _show(tester, const TodosPage(), book: const AgendaBook(), model: ScriptedModel([]));
    await tester.tap(find.bySemanticsLabel('语音输入'));
    await run(tester, 1500);
    for (var i = 0; i < 40; i++) {
      _recorder.feed(Uint8List.fromList([for (var j = 0; j < 1120; j++) (j * (i % 7)) % 90]));
      await tester.pump(const Duration(milliseconds: 35));
    }
    await _shot(tester, 'voice-recording');
    // 测试里的时钟不走，录音时长按真实时间算。
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
    await tester.tap(find.bySemanticsLabel('完成').last);
    await run(tester, 2000);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, _said);
    expect(store.book.todos, isEmpty);
    await _shot(tester, 'voice-filled');
  });

  testWidgets('通知页加入待办：正文、发布时间交给模型，以前移除过的也能再加', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('{"items":[{"kind":"todo","title":"提交申请表","quote":"请于本周五前提交申请表"}]}'), done],
    ]);
    final source = noticeSource(NoticeDetail(
      id: 7,
      articleId: 8,
      title: '关于申报项目的通知',
      org: '教务处',
      publishedAt: DateTime(2026, 12, 1, 9),
      categories: const [],
      visitCount: 1,
      contentHtml: '<p>请于本周五前<b>提交申请表</b>。</p>',
      attachments: const [],
    ));
    final store = await _show(
      tester,
      Builder(builder: (context) => TextButton(onPressed: () => intake(context, source), child: const Text('打开'))),
      book: const AgendaBook(dismissed: {'notice:7'}),
      model: model,
    );
    await tester.tap(find.text('打开'));
    await run(tester);
    expect(model.requests.single.last.content, allOf(contains('发布于 2026-12-01'), contains('请于本周五前提交申请表')));
    await tester.tap(find.text('添加 1 项'));
    await run(tester);
    expect(store.book.todos.values.single.origin!.id, 'notice:7');
    await tester.tap(find.text('撤销'));
    await run(tester);
    expect(store.book.todos, isEmpty);
    expect(store.book.dismissed, {'notice:7'});
  });

  testWidgets('从一门课的页面粘贴：读不出是哪门课的归到它，读出来的照旧', (tester) async {
    final model = ScriptedModel([
      [
        const TextDelta('{"items":[{"title":"交实验报告","course":"数据库系统"},{"title":"准备展示","next_class":true}]}'),
        done,
      ],
    ]);
    final course = AgendaLink(to: courseId('计量经济学01班'), title: '计量经济学');
    final store = await _show(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) =>
              TextButton(onPressed: () => intake(context, const IntakeSource.text(message), course: course), child: const Text('打开')),
        ),
      ),
      book: const AgendaBook(),
      model: model,
    );
    await tester.tap(find.text('打开'));
    await run(tester);
    await tester.tap(find.text('添加 2 项'));
    await run(tester);
    expect([for (final t in store.book.todos.values) t.about.single.to], [courseId('数据库系统01班'), course.to]);
    // 「下次课前」也按这门课算。
    expect(store.book.todos.values.last.due!.anchor!.to, course.to);
  });

  testWidgets('粘贴：剪贴板是空的不给「粘贴」；没设模型照原样添加；没找到、出错重试都说清楚', (tester) async {
    clipboard(tester, null);
    var store = await _show(tester, const TodosPage(), book: const AgendaBook());
    await tester.tap(find.byType(TextField));
    await run(tester);
    expect(find.byTooltip('粘贴'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    clipboard(tester, message);
    store = await _show(tester, const TodosPage(), book: const AgendaBook());
    await paste(tester);
    await run(tester);
    expect(store.book.todos, hasLength(1));

    final model = ScriptedModel([
      [const TextDelta('抱歉，我不明白'), done],
      [const TextDelta('{"items":[]}'), done],
    ]);
    await tester.pumpWidget(const SizedBox());
    await _show(tester, const TodosPage(), book: const AgendaBook(), model: model);
    await paste(tester);
    await run(tester);
    await _shot(tester, 'paste-failed');
    await tester.tap(find.text('重试'));
    await run(tester);
    expect(find.text('未找到可添加的内容'), findsOneWidget);
    await _shot(tester, 'paste-none');
    await tester.tapAt(const Offset(200, 40));
    await run(tester);
    // 没添加成，写的还在。
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, message);
  });

  testWidgets('从群聊分享截图：面板盖在群聊上，添加后留在原处，点「查看」进 App', (tester) async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('rucgo/share');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'read' ? {'text': null, 'images': [numberImage(42)]} : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final model = ScriptedModel([
      [TextDelta(reply()), done],
    ]);
    final store = await _show(
      tester,
      const ShareApp(window: ShareWindow()),
      book: const AgendaBook(),
      model: model,
      share: true,
      settle: false,
      around: (app) => Stack(textDirection: TextDirection.ltr, children: [
        const Positioned.fill(child: ColoredBox(color: Color(0xFFDDE7DD))),
        app,
      ]),
    );
    // 缩图在另一个 isolate 里做，要走真的时间。
    for (var i = 0; i < 20 && find.text('3 项').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await run(tester, 100);
    }
    await run(tester);
    expect(model.requests.single.last.images, 1);
    // 不联网也算得出下次课前。
    expect(find.textContaining('下次课前'), findsOneWidget);
    await _shot(tester, 'share-found');
    await tester.tap(find.text('添加 3 项'));
    await run(tester);
    expect(store.book.todos, hasLength(3));
    expect(store.book.todos.values.first.origin!.kind, 'image');
    expect(find.text('已添加 3 项'), findsOneWidget);
    await _shot(tester, 'share-added');
    await tester.tap(find.text('查看'));
    await run(tester);
    final last = calls.last;
    expect(last.method, 'open');
    expect(Uri.parse(last.arguments as String).queryParameters['to'], '["todos"]');
    expect(calls.where((c) => c.method == 'close'), isEmpty);
  });

  testWidgets('Remi 的回答：添加待办的结果卡能撤销，查到的待办排成一列', (tester) async {
    final due = addDays(_monday, 11);
    var undone = false;
    final card = ActionResultCard(ActionResult(
      kind: ActionKind.agendaAdd,
      title: '2 项',
      lines: const ['交实验报告，1月1日 周五 22:00', '填写分组名单，12月24日 周四 14:00'],
      describe: '添加待办',
      undo: () async => undone = true,
    ));
    await _show(tester, ListView(padding: const EdgeInsets.fromLTRB(20, 80, 20, 20), children: [
      ViewComponent(part: ComponentPart(layout: ViewLayout.group, title: null, items: [CardItem(card)])),
      const SizedBox(height: 16),
      ViewComponent(
        part: ComponentPart(layout: ViewLayout.list, title: '待办', items: [
          TodoItem(title: '交实验报告', due: TodoDue.at(due.add(const Duration(hours: 22))), done: false),
          TodoItem(title: '归还借阅的图书', due: TodoDue.day(_today), done: false),
          const TodoItem(title: '领取学生证', due: null, done: true),
        ]),
      ),
    ]));
    expect(find.text('日程与待办'), findsOneWidget);
    expect(find.text('已添加'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    await _shot(tester, 'remi');
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(undone, isTrue);
    expect(find.text('已撤销'), findsOneWidget);
  });

  testWidgets('迷你应用列的待办、改过的日程：写明来自哪个应用、谁改的', (tester) async {
    const app = 'app:loans';
    addTearDown(() => UserApps.installed = const []);
    final exam = AgendaEvent(
      id: 'exam:1',
      title: '学术英语写作（带词典）',
      source: 'exam',
      kind: EventKind.exam,
      start: _today.add(const Duration(hours: 10)),
      end: _today.add(const Duration(hours: 12)),
      place: '公共教学一楼1203',
    );
    await _show(tester, const TodosPage());
    final container = ProviderScope.containerOf(tester.element(find.byType(TodosPage)));
    // 只要它的名字和图标，不让它真的跑起来。
    UserApps.installed = const [loansApp];
    await container.read(pluginKernelProvider).install(_Lists([
      AgendaTodo(
        id: '$app:1',
        title: '归还相机',
        source: app,
        open: app,
        can: const {AgendaCan.hide},
        due: TodoDue.at(_today.add(const Duration(hours: 20))),
      ),
    ]));
    await tester.pumpAndSettle();
    expect(find.text('归还相机'), findsOneWidget);
    await _shot(tester, 'app-todos');
    expect(find.text('打开'), findsOneWidget);

    UserApps.installed = const [];
    await _show(
      tester,
      opened(AgendaEvent(
        id: exam.id,
        title: exam.title,
        source: exam.source,
        kind: exam.kind,
        start: exam.start,
        end: exam.end,
        place: exam.place,
        change: (app: app, before: exam),
      )),
    );
    UserApps.installed = const [loansApp];
    await tap(tester, '开');
    expect(find.text('修改者'), findsOneWidget);
    await _shot(tester, 'app-event-changed');
  });
}

/// 替应用往待办里列几件。
class _Lists extends Plugin {
  _Lists(this.todos);

  final List<AgendaTodo> todos;

  @override
  String get id => 'test.lists';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.contribute(agendaTodoList, (_) => todos);
}
