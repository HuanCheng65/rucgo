import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/courses/exams_page.dart';

import 'support/reminders.dart';
import 'support/fills.dart';

/// 批次与空表是真实回包；有考试的那张表是照网页模板合成的，见样本里的 `_note`。
Map<String, dynamic> _fixture() => asJsonObject(
    File('test/fixtures/undergraduate_exams.json').readAsStringSync());

class _FakeRepo implements UndergraduateRepository {
  _FakeRepo(this.table);

  final String table;

  @override
  Future<List<(ExamBatch, List<Exam>)>> exams() async {
    final batches =
        parseExamBatches(asJsonObject(_fixture()['batches']), '2026-2027-1');
    return [
      for (final batch in batches)
        (batch, parseExams(asJsonObject(_fixture()[table]))),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('替身里没有 ${invocation.memberName}');
}

Future<ReminderScheduler> _show(WidgetTester tester, String table) async {
  final prefs = MemoryPrefs();
  final scheduler = ReminderScheduler(
      port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => null);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      undergraduateRepositoryProvider.overrideWithValue(_FakeRepo(table)),
      preferencesProvider.overrideWithValue(prefs),
      reminderSchedulerProvider.overrideWithValue(scheduler),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: fillsHost,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: const ExamsPage(),
    ),
  ));
  await tester.pumpAndSettle();
  return scheduler;
}

void main() {
  test('批次清单里只留本学期的', () {
    final batches =
        parseExamBatches(asJsonObject(_fixture()['batches']), '2026-2027-1');
    expect(batches, hasLength(1));
    expect(batches.single.name, '期末考试');

    final older =
        parseExamBatches(asJsonObject(_fixture()['batches']), '2025-2026-1');
    expect(older.single.note, contains('冲突课程'));
  });

  test('空格子是空字符串：一场都没有', () {
    expect(parseExams(asJsonObject(_fixture()['emptyTable'])), isEmpty);
  });

  test('按行再按列读下来就是先后顺序；考场、座位有才有', () {
    final exams = parseExams(asJsonObject(_fixture()['filledTable']));

    expect(exams.map((e) => e.course), [
      '数据结构',
      '概率论与数理统计',
      '大学英语',
      '中国近现代史纲要',
    ]);
    expect(exams.first.session, '第一周上午');
    expect(exams.first.weekday, 2);
    expect(exams.first.seat, '12');
    expect(exams[2].room, isNull);
    expect(exams[2].conflict, isTrue);
    expect(exams.first.conflict, isFalse);
  });

  test('格子既不是空字符串也不是数组，就是没见过的形状', () {
    final body = asJsonObject(_fixture()['emptyTable']);
    ((body['data'] as List).first as Map)['xq1'] = 3;
    expect(() => parseExams(body), throwsFormatException);
  });

  testWidgets('本学期没有考试就直说', (tester) async {
    await _show(tester, 'emptyTable');
    expect(find.text('本学期暂无考试安排'), findsOneWidget);
  });

  testWidgets('有考试：按场次分组，冲突的标出来，没分考场的写待定', (tester) async {
    await _show(tester, 'filledTable');

    expect(find.text('第一周上午'), findsOneWidget);
    expect(find.text('数据结构'), findsOneWidget);
    expect(find.text('公共教学二楼2101 · 座位 12'), findsOneWidget);
    expect(find.text('时间冲突'), findsNWidgets(2));
    expect(find.text('考场待定'), findsOneWidget);
  });

  testWidgets('右上角的铃铛按考试提醒开关换样子，点开是提醒设置', (tester) async {
    final scheduler = await _show(tester, 'emptyTable');
    // 考试提醒默认开着。
    expect(find.byIcon(Icons.notifications_active_rounded), findsOneWidget);
    expect(find.byTooltip('考试提醒：已开启'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.notifications_active_rounded));
    await tester.pumpAndSettle();
    expect(find.text('考试前'), findsOneWidget);
    await tester.tap(find.text('考试前'));
    await tester.pumpAndSettle();
    expect(scheduler.settings.isOn(ReminderKind.exams), isFalse);

    final NavigatorState navigator = tester.state(find.byType(Navigator));
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.notifications_none_rounded), findsOneWidget);
    expect(find.byTooltip('考试提醒：未开启'), findsOneWidget);
  });

  testWidgets('应用能往每场考试里放东西', (tester) async {
    await installFills(tester);
    await _show(tester, 'filledTable');
    await expectFills(tester, 'exams');
  });
}
