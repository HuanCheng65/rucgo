import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/today/tiles/tile_contents.dart';
import 'package:rucgo/ui/today/tiles/tile_surface.dart';

/// 按日子给日程：问一段日子，每天都回一份，没有事的那天也在（与服务端一致）。
class _Portal implements PortalRepository {
  _Portal(this.byDay);

  final Map<DateTime, List<ScheduleEvent>> byDay;

  /// 问过的区间，「起–止」。
  final asked = <String>[];

  @override
  Future<List<ScheduleDay>> schedule({
    required DateTime from,
    required DateTime to,
  }) async {
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day);
    asked.add('${start.month}/${start.day}–${end.month}/${end.day}');
    return [
      for (var d = start; !d.isAfter(end); d = DateTime(d.year, d.month, d.day + 1))
        ScheduleDay(day: d, events: byDay[d] ?? const []),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('日程磁贴不该用到 ${invocation.memberName}');
}

/// 没开过课表页：本机没有课表缓存，课的颜色退回中性色。
class _NoTimetable implements GraduateRepository {
  @override
  Future<Cached<List<Term>>?> cachedTerms() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('日程磁贴不该用到 ${invocation.memberName}');
}

ScheduleEvent _class(DateTime from, DateTime to, String title, String room) =>
    ScheduleEvent(
      title: title,
      location: room,
      note: '课程:$title;上课时间：星期1 第7～9节;老师:某某',
      category: '课表',
      categoryId: -2,
      from: from,
      to: to,
    );

DateTime _day(int offset) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day + offset);
}

Future<_Portal> _show(WidgetTester tester, Map<DateTime, List<ScheduleEvent>> byDay) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final portal = _Portal(byDay);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      portalRepositoryProvider.overrideWithValue(portal),
      graduateRepositoryProvider.overrideWithValue(_NoTimetable()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      // 默认布局里日程那块：四格宽、三格高，一格 80。
      home: const Scaffold(
        body: TileCell(
          size: 80,
          child: TileLevelScope(
            level: TileLevel.calm,
            child: SizedBox(
              width: 350,
              height: 260,
              child: ScheduleTile(extent: TileExtent(4, 3)),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  return portal;
}

void main() {
  testWidgets('今天还有：下一件最大，其余排在「之后」里', (tester) async {
    final now = DateTime.now();
    await _show(tester, {
      _day(0): [
        _class(now.add(const Duration(minutes: 1)), now.add(const Duration(minutes: 2)),
            '网络与通信01', '立德807'),
        _class(now.add(const Duration(minutes: 3)), now.add(const Duration(minutes: 4)),
            '分布式系统01', '明德主楼'),
      ],
    });

    // 没有课表缓存时用日程自己的标题。
    expect(find.text('网络与通信01'), findsOneWidget);
    expect(find.text('立德807 · 第 7–9 节'), findsOneWidget);
    expect(find.text('分布式系统01 · 明德主楼'), findsOneWidget);
    expect(find.text('今天还有 2 节'), findsOneWidget);
  });

  testWidgets('今天的都过去了：显示往后最近有安排的那一天', (tester) async {
    final now = DateTime.now();
    final tomorrow = _day(1);
    final portal = await _show(tester, {
      _day(0): [
        _class(now.subtract(const Duration(hours: 2)),
            now.subtract(const Duration(hours: 1)), '网络与通信01', '立德807'),
      ],
      tomorrow: [
        _class(tomorrow.add(const Duration(hours: 8)), tomorrow.add(const Duration(hours: 10)),
            '数据库系统', '公教一 1105'),
      ],
    });

    expect(find.text('网络与通信01'), findsNothing);
    expect(find.text('数据库系统'), findsOneWidget);
    expect(find.text('08:00'), findsOneWidget);
    // 今天是周日时，明天已经是下周：要多问一次下周。
    final sunday = DateTime.now().weekday == DateTime.sunday;
    expect(find.text(sunday ? '本周的安排已结束' : '今天的安排已结束'), findsOneWidget);
    expect(portal.asked, hasLength(sunday ? 2 : 1));
  });

  testWidgets('两周都没有才说没有，只按周问两次', (tester) async {
    final portal = await _show(tester, {});

    expect(find.text('两周内没有安排'), findsOneWidget);
    expect(portal.asked, hasLength(2));
  });
}
