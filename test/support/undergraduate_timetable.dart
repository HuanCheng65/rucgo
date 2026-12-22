import 'dart:io';

import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/undergraduate/jw_timetable.dart';

/// 本科教务课表的真回包（2025-2026 秋季学期）：并行计算01班 星期二第 9–10 节，
/// 1–4、6–16 周；第一周从 2025-09-08 开始。
Timetable undergraduateFixtureTimetable() {
  final f = asJsonObject(File('test/fixtures/undergraduate_timetable.json').readAsStringSync());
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
