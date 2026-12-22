import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/agenda/school.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/graduate/timetable_source.dart' show TermTimetable;
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/agenda/event_editor.dart';
import 'package:rucgo/ui/agenda/todos_page.dart';
import 'package:rucgo/ui/timetable/timetable_page.dart';

import '../support/calendar.dart';
import '../support/reminders.dart';

/// 给了 AGENDA_SHOTS（一个文件夹）就把各屏存成图，用来对照原型。
final _shots = Platform.environment['AGENDA_SHOTS'];
final _boundary = GlobalKey();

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

Future<MemoryAgendaStore> _show(WidgetTester tester, Widget page,
    {AgendaBook? book, Brightness brightness = Brightness.light, bool examsFail = false, int evaluationDays = 9}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final store = MemoryAgendaStore(book ?? _book());
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      agendaStoreProvider.overrideWithValue(store),
      preferencesProvider.overrideWithValue(MemoryPrefs({SettingKeys.locale: 'zh'})),
      portalRepositoryProvider.overrideWithValue(_Portal()),
      undergraduateRepositoryProvider.overrideWithValue(_Source()),
      graduateRepositoryProvider.overrideWithValue(_NoGraduate()),
      calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: MemoryPrefs())),
      evaluationReminderProvider.overrideWith((ref) async => _evaluation(evaluationDays)),
      examsProvider.overrideWith((ref) async => examsFail
          ? throw const FormatException('考试安排的 data 不是数组')
          : [
              (
                const ExamBatch(id: 'e', term: '2026-2027-1', name: '期末考试', note: null),
                [
                  Exam(
                    course: '学术英语写作',
                    time: '${_date(addDays(_monday, 4))} 10:00-12:00',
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
    child: RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(brightness),
        home: Scaffold(body: page),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return store;
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('待办页：自己的与评教排在一起，勾选后进已完成，可以撤销', (tester) async {
    final store = await _show(tester, const TodosPage());
    expect(find.text('提交班级信息表'), findsOneWidget);
    expect(find.text('完成 3 门课的评教'), findsOneWidget);
    expect(find.text('已完成 1'), findsOneWidget);
    await _shot(tester, 'todos');

    await tester.tap(find.bySemanticsLabel('完成').first);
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

  testWidgets('待办页：输入条添加；详情里改截止、删除', (tester) async {
    final store = await _show(tester, const TodosPage(), book: const AgendaBook());
    await tester.enterText(find.byType(TextField), '交实验报告');
    await tester.pump();
    await tester.tap(find.byTooltip('添加待办'));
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
    testWidgets('日程页按周：课、考试、预约、自己加的都在（${brightness.name}）', (tester) async {
      await _show(tester, const TimetablePage(), brightness: brightness);
      expect(find.text('网络与通信'), findsWidgets);
      expect(find.text('学术英语写作'), findsWidgets);
      expect(find.text('小组讨论'), findsOneWidget);
      expect(find.text('立德楼研讨室305'), findsOneWidget);
      await _shot(tester, 'week-${brightness.name}');
    });

    testWidgets('日程页按天（${brightness.name}）', (tester) async {
      await _show(tester, const TimetablePage(), brightness: brightness, evaluationDays: 0);
      await tester.tap(find.byTooltip('按天看'));
      await tester.pumpAndSettle();
      expect(find.text('提交班级信息表'), findsOneWidget);
      expect(find.text('完成 3 门课的评教'), findsOneWidget);
      await _shot(tester, 'day-${brightness.name}');
    });
  }

  testWidgets('课程详情里直接加待办，截止是下次课前', (tester) async {
    final store = await _show(tester, const TimetablePage(), book: const AgendaBook());
    await tester.tap(find.text('数据库系统').first);
    await tester.pumpAndSettle();
    await _shot(tester, 'course');
    await tester.enterText(find.byType(TextField).last, '交第三次作业');
    await tester.pump();
    await tester.tap(find.byTooltip('添加待办'));
    await tester.pumpAndSettle();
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

  testWidgets('考试取不到：别的照常，说明取不到的是考试', (tester) async {
    await _show(tester, const TimetablePage(), examsFail: true);
    expect(find.text('网络与通信'), findsWidgets);
    expect(find.textContaining('考试安排加载失败'), findsOneWidget);
    await _shot(tester, 'exams-failed');
  });
}
