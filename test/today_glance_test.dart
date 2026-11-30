import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/ui/today/today_glance.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Prefs implements SharedPreferencesWithCache {
  _Prefs(this.values);

  final Map<String, Object> values;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('一览不该用到 ${invocation.memberName}');
}

/// 今天是第 12 周：开学在 11 周前那个周一。
TermCalendar _term() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1) - 11 * 7);
  final breakStart = monday.add(const Duration(days: 18 * 7));
  return TermCalendar(termStart: monday, breakStart: breakStart, milestones: [
    Milestone(kind: MilestoneKind.termStart, name: '学期开始', start: monday, end: monday),
    Milestone(kind: MilestoneKind.vacation, name: '寒假', start: breakStart, end: breakStart),
  ]);
}

/// 开着的评教批次，离截止还有 [daysLeft] 天，两门没提交。
EvaluationReminder _evaluation(int daysLeft) {
  final now = DateTime.now();
  String stamp(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} 00:00:00';
  final batch = EvaluationBatch({
    'id': 'b',
    'pjpc_name': '期末评教',
    'kssj': stamp(now.subtract(const Duration(days: 14))),
    'jssj': stamp(DateTime(now.year, now.month, now.day + daysLeft)),
    'pjdffscode': '1',
  });
  EvaluationCourse course(String name) =>
      EvaluationCourse({'ids': name, 'kc_name': name, 'sfsavecode': '0', 'sfsubmitcode': '0'});
  return EvaluationReminder(
      round: EvaluationRound(batch: batch, forbidden: false, courses: [course('并行计算'), course('数据库')]));
}

/// 默认页面上只放了一块成绩：余额、电量这些都没放。
Future<void> _show(WidgetTester tester,
    {required int balance, List<String> members = const ['grades'], EvaluationReminder? evaluation}) async {
  final layout = jsonEncode([
    for (final (i, id) in members.indexed)
      TileSlot(key: id, members: [id], rect: GridRect(id, i, 0, 1, 1)).toJson(),
  ]);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(_Prefs({todayTilesKey: layout})),
      termCalendarProvider.overrideWith((ref) async => _term()),
      cardAccountProvider.overrideWith((ref) async => CardAccount(
            balance: balance,
            statusLabel: '正常',
            validUntil: DateTime(2030),
            lastTradeAt: null,
            serial: 'x',
            holder: 'x',
            kind: 'x',
          )),
      // 其余没放的磁贴各自的数据一直在取：不紧急，一览不提它们。
      dormPowerProvider.overrideWith((ref) => Completer<DormPower>().future),
      evaluationReminderProvider.overrideWith((ref) async => evaluation),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: TodayGlance(nav: TodayNav(openCard: () {}, openTimetable: () {})),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('平时：星期与第几周', (tester) async {
    await _show(tester, balance: 8630);

    final weekday = DateFormat.EEEE('zh').format(DateTime.now());
    expect(find.text('$weekday · 第 12 周'), findsOneWidget);
  });

  testWidgets('没放余额、余额又不够一顿饭：一览换成这件事', (tester) async {
    await _show(tester, balance: 430);

    expect(find.text('¥4.30'), findsOneWidget);
  });

  testWidgets('评教期还没到最后三天：一览也提醒', (tester) async {
    await _show(tester, balance: 8630, evaluation: _evaluation(6));

    expect(find.text('还剩 6 天'), findsOneWidget);
    expect(find.text('评教 2 门未提交'), findsOneWidget);
  });

  testWidgets('页面上放了评教磁贴：一览照样提醒', (tester) async {
    await _show(tester, balance: 8630, members: ['grades', 'evaluation'], evaluation: _evaluation(6));

    expect(find.text('评教 2 门未提交'), findsOneWidget);
  });

  testWidgets('评教都提交了：一览回到平时', (tester) async {
    await _show(tester, balance: 8630, evaluation: null);

    final weekday = DateFormat.EEEE('zh').format(DateTime.now());
    expect(find.text('$weekday · 第 12 周'), findsOneWidget);
  });
}
