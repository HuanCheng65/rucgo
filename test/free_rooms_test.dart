import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';
import 'package:rucgo/ui/courses/free_rooms_page.dart';

import 'support/fills.dart';
import 'support/reminders.dart' show MemoryPrefs;

/// 2026-11-28 从本科教务「自习教室查询」取的真实回包：作息时间、某时段各楼空闲数、
/// 求是楼的空教室。只有公共信息；作息记录里的工号已抹掉。
Map<String, dynamic> _fixture() => asJsonObject(
    File('test/fixtures/undergraduate_rooms.json').readAsStringSync());

class _FakeRepo implements UndergraduateRepository {
  _FakeRepo(this.term);

  final RoomTerm term;
  final asked = <String>[];

  @override
  Future<RoomTerm> roomTerm() async => term;

  @override
  Future<List<BuildingVacancy>> vacancies(
      RoomTerm term, DateTime day, RoomPeriod period) async {
    asked.add('${term.slotOf(day)} ${period.smallPeriods}');
    if (hold case final hold?) await hold.future;
    return [?first, ...parseBuildings(asJsonObject(_fixture()['buildings']))];
  }

  Completer<void>? hold;

  @override
  Future<List<FreeRoom>> freeRooms(RoomTerm term, BuildingVacancy building,
          DateTime day, RoomPeriod period) async {
    roomsAsked++;
    return parseFreeRooms(asJsonObject(_fixture()['rooms']));
  }

  int roomsAsked = 0;

  /// 排在最前面的一栋楼，用来看校区的次序。
  BuildingVacancy? first;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('替身里没有 ${invocation.memberName}');
}

void main() {
  test('作息按大节列出，起止与网页一致', () {
    final periods = parseRoomPeriods(asJsonObject(_fixture()['periods']));

    expect(periods, hasLength(7));
    expect(periods.first.name, '第一大节');
    expect(periods.first.smallPeriods, '01,02');
    expect(periods.first.from, const Duration(hours: 8));
    expect(periods.last.to, const Duration(hours: 21, minutes: 10));
  });

  test('各楼空闲数与空教室清单', () {
    final buildings = parseBuildings(asJsonObject(_fixture()['buildings']));
    expect(buildings, hasLength(11));
    expect(buildings.first.name, '公共教学二楼');
    expect(buildings.first.free, 74);
    expect(buildings.first.total, 79);
    expect(buildings.map((b) => b.campus).toSet(), {'中关村校区', '苏州校区'});

    final rooms = parseFreeRooms(asJsonObject(_fixture()['rooms']));
    expect(rooms, hasLength(6));
    expect(rooms.first.name, '求是0120');
  });

  test('条数对不上就是没取全，直接抛', () {
    final body = asJsonObject(_fixture()['rooms']);
    (body['data'] as Map)['rowCount'] = 99;
    expect(() => parseFreeRooms(body), throwsFormatException);
  });

  test('日期换成第几周星期几；学期外的日子不算', () {
    final term = RoomTerm(
      code: '2026-2027-1',
      firstMonday: DateTime(2026, 9, 7),
      weeks: 18,
      periods: const [],
    );
    expect(term.slotOf(DateTime(2026, 11, 28, 15, 30)), (12, 6));
    expect(term.slotOf(DateTime(2026, 9, 6)), isNull);
    expect(term.slotOf(term.lastDay), (18, 7));
    expect(term.slotOf(term.lastDay.add(const Duration(days: 1))), isNull);
  });

  Future<_FakeRepo> show(WidgetTester tester, {MemoryPrefs? prefs}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    final repo = _FakeRepo(RoomTerm(
      code: 'test',
      // 让今天落在学期中间。
      firstMonday: DateTime(now.year, now.month, now.day)
          .subtract(Duration(days: now.weekday - 1 + 7)),
      weeks: 18,
      periods: parseRoomPeriods(asJsonObject(_fixture()['periods'])),
    ));
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        undergraduateRepositoryProvider.overrideWithValue(repo),
        preferencesProvider.overrideWithValue(prefs ?? MemoryPrefs()),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        builder: fillsHost,
        theme: rucTheme(Brightness.light),
        home: const FreeRoomsPage(),
      ),
    ));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('应用能往每栋楼、每间教室里放东西', (tester) async {
    await installFills(tester);
    await show(tester);
    await expectFills(tester, 'free-rooms');
    await tester.tap(find.text('求是楼'));
    await tester.pumpAndSettle();
    await expectFills(tester, 'free-rooms-open');
  });

  testWidgets('默认今天的下一个大节；点开一栋楼列出空教室', (tester) async {
    final repo = await show(tester);

    expect(find.text('今天'), findsOneWidget);
    expect(repo.asked, hasLength(1));
    expect(find.text('中关村校区'), findsOneWidget);
    expect(find.text('空闲 74/79'), findsOneWidget);

    await tester.tap(find.text('求是楼'));
    await tester.pumpAndSettle();
    expect(find.text('求是0120'), findsOneWidget);
  });

  testWidgets('换日子：没取到时旧的淡着垫在下面、点不动，取到了再接上', (tester) async {
    final repo = await show(tester);
    final hold = repo.hold = Completer<void>();
    // 今天的课都上完以后，一打开就是明天。
    final now = DateTime.now();
    final late = Duration(hours: now.hour, minutes: now.minute) >= const Duration(hours: 21, minutes: 10);
    await tester.tap(find.text(late ? '今天' : '明天'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.asked, hasLength(2));
    expect(find.text('空闲 74/79'), findsOneWidget);
    expect(find.text('求是楼').hitTestable(), findsNothing);
    hold.complete();
    await tester.pumpAndSettle();
    expect(find.text('求是楼').hitTestable(), findsOneWidget);
    await tester.tap(find.text('求是楼'));
    await tester.pumpAndSettle();
    expect(find.text('求是0120'), findsOneWidget);
  });

  testWidgets('自己所在的校区排在最前，不管哪边空得多', (tester) async {
    final repo = await show(tester);
    repo.first = const BuildingVacancy(id: 'x', name: '通州一号楼', campus: '通州校区', free: 99, total: 99);
    double top(String campus) => tester.getTopLeft(find.text(campus)).dy;
    Future<void> refresh() async {
      await tester.fling(find.byType(CustomScrollView), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
    }

    await refresh();
    expect(top('中关村校区'), lessThan(top('通州校区')));

    await tester.pumpWidget(const SizedBox());
    final other = await show(tester, prefs: MemoryPrefs({'today.campus': 'tongzhou'}));
    other.first = repo.first;
    await refresh();
    expect(top('通州校区'), lessThan(top('中关村校区')));
  });

  testWidgets('下拉刷新等到真正取完；展开着的楼，教室清单一起重取', (tester) async {
    final repo = await show(tester);
    await tester.tap(find.text('求是楼'));
    await tester.pumpAndSettle();
    expect(repo.roomsAsked, 1);

    final hold = repo.hold = Completer<void>();
    await tester.fling(find.byType(CustomScrollView), const Offset(0, 400), 1000);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    hold.complete();
    await tester.pumpAndSettle();
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(repo.roomsAsked, 2);
    expect(find.text('求是0120'), findsOneWidget);
  });
}
