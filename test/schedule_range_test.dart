import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/assistant_data_provider.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/graduate/timetable_source.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/undergraduate/jw_timetable.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';

const _term = Term(code: '2025-2026-1', name: '2025-2026学年秋季学期');

class _Portal implements PortalRepository {
  final asked = <(DateTime, DateTime)>[];

  @override
  Future<List<ScheduleDay>> schedule({required DateTime from, required DateTime to}) async {
    asked.add((from, to));
    return [
      for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1))
        ScheduleDay(day: d, events: const []),
    ];
  }

  @override
  Future<Cached<CalendarNotes>?> cachedCalendarNotes({required DateTime from, required DateTime to}) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _Jw implements UndergraduateRepository {
  @override
  Future<Cached<List<Term>>?> cachedTerms() async => Cached(value: const [_term], fetchedAt: DateTime(2025, 9, 1));

  @override
  Term defaultTerm(List<Term> terms) => terms.first;

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async {
    final f = asJsonObject(File('test/fixtures/undergraduate_timetable.json').readAsStringSync());
    final (monday, weeks) = parseJwCalendar(f['calendar']);
    final timetable = buildJwTimetable(_term,
        arrangements: f['list'],
        unscheduled: f['nokb'],
        periods: parseJwPeriods(f['modes']),
        firstMonday: monday,
        weekCount: weeks);
    return Cached(value: TermTimetable(timetable, const CourseTints.empty()), fetchedAt: DateTime(2025, 9, 1));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  test('门户漏了的课，Remi 与迷你应用取的那份里也补上；按周分开取', () async {
    final portal = _Portal();
    final container = ProviderContainer(retry: (_, _) => null, overrides: [
      portalRepositoryProvider.overrideWithValue(portal),
      undergraduateRepositoryProvider.overrideWithValue(_Jw()),
      accountProvider.overrideWith((ref) async => const Account(identities: [
            Identity(code: '1', name: '张宇', category: '学生', alumni: false, orgCode: '', orgName: '', levelText: '本科'),
          ], currentCode: '1')),
    ]);
    addTearDown(container.dispose);

    // Remi 走的路。
    final data = container.read(assistantDataProvider)('中关村校区');
    final day = await data.schedule(DateTime(2025, 9, 9), DateTime(2025, 9, 9));
    expect(day.single.events.single.title, '并行计算01班');

    // 迷你应用走的路，跨三周。
    portal.asked.clear();
    final sub = container.listen(
        scheduleRangeProvider((from: DateTime(2025, 9, 8), to: DateTime(2025, 9, 23))).future, (_, _) {});
    final days = await sub.read();
    expect(portal.asked, [
      (DateTime(2025, 9, 8), DateTime(2025, 9, 14)),
      (DateTime(2025, 9, 15), DateTime(2025, 9, 21)),
      (DateTime(2025, 9, 22), DateTime(2025, 9, 23)),
    ]);
    expect(days, hasLength(16));
    expect([for (final d in days) if (d.events.any((e) => e.title == '并行计算01班')) d.day.day], [9, 10, 16, 17, 23]);
  });
}
