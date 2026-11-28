import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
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

/// 页面上只放了一块成绩：余额、电量这些都没放。
Future<void> _show(WidgetTester tester, {required int balance}) async {
  final layout = jsonEncode([
    const TileSlot(key: 'g', members: ['grades'], rect: GridRect('g', 0, 0, 1, 1)).toJson(),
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
}
