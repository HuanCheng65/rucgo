import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/calendar/calendar_plan.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/state/calendar_sync.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/graduate/timetable_source.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/repair/repair_repository.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';
import 'support/settings.dart';
import 'support/snapshots.dart';

/// 存着的够新就不再问学校的几处。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting('zh'));

  group('电量', () {
    late DateTime now;
    late _Card card;
    late ProviderContainer container;

    setUp(() {
      now = DateTime(2026, 12, 25, 9);
      card = _Card();
      container = ProviderContainer.test(retry: (_, _) => null, overrides: [
        smartcardRepositoryProvider.overrideWithValue(card),
        snapshotStoreProvider.overrideWithValue(MemorySnapshots()),
        sourceClockProvider.overrideWithValue(() => now),
      ]);
    });

    test('宿舍记一天，这一天里只查电量', () async {
      await container.read(dormPowerProvider.future);
      now = now.add(const Duration(hours: 23));
      final power = await container.refresh(dormPowerProvider.future);
      expect((power.dorm?.room.id, card.bindings, card.powers), ('532', 1, 2));

      now = now.add(const Duration(hours: 2));
      await container.refresh(dormPowerProvider.future);
      expect(card.bindings, 2);
    });

    test('记着的宿舍查不了：重新问绑定', () async {
      await container.read(dormPowerProvider.future);
      card.room = '101';
      final power = await container.refresh(dormPowerProvider.future);
      expect((power.dorm?.room.id, card.bindings), ('101', 2));
    });

    test('没绑定的不记', () async {
      card.room = null;
      await container.read(dormPowerProvider.future);
      card.room = '532';
      expect((await container.refresh(dormPowerProvider.future)).dorm?.room.id, '532');
    });
  });

  test('报修：取到时记下报过修、还有没有在办的', () async {
    final prefs = MemoryPrefs();
    final repo = _Repairs();
    final container = ProviderContainer.test(retry: (_, _) => null, overrides: [
      preferencesProvider.overrideWithValue(prefs),
      repairRepositoryProvider.overrideWithValue(repo),
    ]);
    container.listen(repairTicketsProvider, (_, _) {});
    await container.read(repairTicketsProvider.future);
    expect((container.read(repairSubmittedProvider), repairPending(prefs)), (false, false));

    repo.state = RepairState.processing;
    await container.refresh(repairTicketsProvider.future);
    expect((container.read(repairSubmittedProvider), repairPending(prefs)), (true, true));

    repo.state = RepairState.done;
    await container.refresh(repairTicketsProvider.future);
    expect((container.read(repairSubmittedProvider), repairPending(prefs)), (true, false));
  });

  test('日历同步：存着的新鲜就不联网，点重试照样重取', () async {
    final timetables = _Timetables();
    final exams = _Exams();
    final portal = _Portal();
    final prefs = MemoryPrefs({CalendarKeys.on: true, CalendarKeys.scope(CalendarScope.personal): false});
    final container = ProviderContainer.test(retry: (_, _) => null, overrides: [
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      settingsProvider.overrideWith(MemorySettings.new),
      accountProvider.overrideWith((ref) async => const Account(identities: [
            Identity(code: '2026000000', name: '某某', category: '学生', alumni: false,
                orgCode: '101700', orgName: '信息学院', levelText: '硕士'),
          ], currentCode: '2026000000')),
      graduateRepositoryProvider.overrideWithValue(timetables),
      undergraduateRepositoryProvider.overrideWithValue(exams),
      portalRepositoryProvider.overrideWithValue(portal),
      calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: prefs)),
    ]);
    final sync = container.read(calendarSyncProvider.notifier);
    (int, int, int) asked() => (timetables.fetches, portal.fetches, exams.fetches);

    await sync.syncAll();
    expect(container.read(calendarSyncProvider).failure, isNull);
    expect(asked(), (1, 1, 1));
    await sync.syncAll();
    expect(asked(), (1, 1, 1));
    await sync.syncAll(force: true);
    expect(asked(), (2, 2, 2));
  });
}

class _Card implements SmartcardRepository {
  /// 现在绑着的房间，只有它查得到电量。
  String? room = '532';
  int bindings = 0, powers = 0;

  @override
  Future<MyDorm?> myDorm() async {
    bindings++;
    return switch (room) {
      final id? => MyDorm(
          building: const DormBuilding(name: '知行1号楼', group: '1'), floor: '5', room: DormRoom(id: id)),
      null => null,
    };
  }

  @override
  Future<Electricity> electricity(DormBuilding building, DormRoom asked) async {
    if (asked.id != room) throw SmartcardRefused('房间不存在');
    powers++;
    return const Electricity(kwh: 12, pricePerKwh: 0.5);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('没用到 ${invocation.memberName}');
}

class _Repairs implements RepairRepository {
  RepairState? state;

  @override
  Future<List<RepairTicket>> tickets() async => [
        if (state case final state?)
          RepairTicket(
            kind: RepairKind.network,
            entityId: '1',
            processId: '1',
            formNo: '1',
            state: state,
            created: DateTime(2026, 12, 24),
            webUrl: Uri.parse('https://example.invalid/1'),
          ),
      ];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('没用到 ${invocation.memberName}');
}

const _term = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');

class _Timetables implements GraduateRepository {
  int fetches = 0;
  Cached<TermTimetable>? _stored;

  @override
  Future<List<Term>> terms() async => const [_term];

  @override
  Future<Cached<List<Term>>?> cachedTerms() async =>
      _stored == null ? null : Cached(value: const [_term], fetchedAt: _stored!.fetchedAt);

  @override
  Term defaultTerm(List<Term> terms) => terms.first;

  @override
  Future<TermTimetable> timetable(Term term) async {
    fetches++;
    final loaded = TermTimetable(
      Timetable(term: term, courses: const [], meetings: const [], periodPlans: const {}, firstMonday: DateTime(2026, 9, 7)),
      const CourseTints.empty(),
    );
    _stored = Cached(value: loaded, fetchedAt: DateTime.now());
    return loaded;
  }

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async => _stored;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('没用到 ${invocation.memberName}');
}

class _Exams implements UndergraduateRepository {
  int fetches = 0;

  @override
  Future<List<(ExamBatch, List<Exam>)>> exams() async {
    fetches++;
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('没用到 ${invocation.memberName}');
}

class _Portal implements PortalRepository {
  int fetches = 0;
  Cached<CalendarNotes>? _stored;

  @override
  Future<CalendarNotes> calendarNotes({required DateTime from, required DateTime to}) async {
    fetches++;
    _stored = Cached(value: const CalendarNotes.empty(), fetchedAt: DateTime.now());
    return _stored!.value;
  }

  @override
  Future<Cached<CalendarNotes>?> cachedCalendarNotes({required DateTime from, required DateTime to}) async => _stored;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('没用到 ${invocation.memberName}');
}
