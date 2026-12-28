import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/l10n/l10n_zh.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_settings.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/state/usage_log.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/ui/today/suggestions.dart';
import 'package:rucgo/ui/today/tiles/suggestions_tile.dart';
import 'package:rucgo/ui/today/tiles/tile_board.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:shared_preferences/shared_preferences.dart';

final L10n _l10n = L10nZh();

/// 一个周三。
DateTime _at(int hour, [int minute = 0]) => DateTime(2026, 12, 2, hour, minute);

Suggestion _card(SuggestionKind kind, double urgency, {String? habitFeature}) => Suggestion(
      kind: kind,
      reason: kind.name,
      body: const TextBody(title: '…'),
      urgency: urgency,
      habitFeature: habitFeature,
      open: (_, _) async {},
    );

BuildingVacancy _building(String name, int free) =>
    BuildingVacancy(id: name, name: name, campus: '中关村校区', free: free, total: 80);

ScheduleEvent _lesson(String title, String room, DateTime from) => ScheduleEvent(
      title: title,
      location: room,
      note: '',
      category: '课表',
      categoryId: -2,
      from: from,
      to: from.add(const Duration(minutes: 95)),
    );

class _Prefs implements SharedPreferencesWithCache {
  _Prefs(this.values);

  final Map<String, Object> values;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  bool? getBool(String key) => values[key] as bool?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> setBool(String key, bool value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('建议不该用到 ${invocation.memberName}');
}

void main() {
  group('打分', () {
    test('新卡型前三次露面有探索加分；点开的比例高的排前面', () {
      final now = _at(12);
      final fresh = _card(SuggestionKind.canteen, 0.6);
      final usual = _card(SuggestionKind.payCode, 0.5);
      final log = [
        // 付款码这个时段露面过五次、点开四次：习惯分 0.8。
        for (var d = 1; d <= 5; d++) UsageEvent(UsageAction.show, 'payCode', now.subtract(Duration(days: d * 7))),
        for (var d = 1; d <= 4; d++) UsageEvent(UsageAction.tap, 'payCode', now.subtract(Duration(days: d * 7))),
      ];
      expect(score(fresh, log, now), closeTo(0.6 * 0.5 + 0.3, 1e-9));
      expect(score(usual, log, now), greaterThan(0.5 * 1.2));
      expect(rank([fresh, usual], log, now, _l10n).map((s) => s.kind), [SuggestionKind.payCode, SuggestionKind.canteen]);
    });

    test('关闭的类不出现；减少的只在没有正常的建议时出现，不论分数高低', () {
      final now = _at(12);
      final canteen = _card(SuggestionKind.canteen, 0.9);
      final payCode = _card(SuggestionKind.payCode, 0.5);
      final grades = _card(SuggestionKind.newGrades, 0.4);
      SuggestLevel levels(SuggestionKind kind) => switch (kind) {
            SuggestionKind.canteen => SuggestLevel.less,
            SuggestionKind.newGrades => SuggestLevel.off,
            _ => SuggestLevel.normal,
          };
      expect(rank([canteen, payCode, grades], const [], now, _l10n, level: levels).map((s) => s.kind),
          [SuggestionKind.payCode]);
      expect(rank([canteen, grades], const [], now, _l10n, level: levels).map((s) => s.kind),
          [SuggestionKind.canteen]);
      expect(rank([grades], const [], now, _l10n, level: levels), isEmpty);
    });

    test('只放最高的两条', () {
      final now = _at(12);
      final cards = [
        _card(SuggestionKind.canteen, 0.6),
        _card(SuggestionKind.payCode, 0.5),
        _card(SuggestionKind.newGrades, 0.9),
      ];
      expect(rank(cards, const [], now, _l10n).map((s) => s.kind), [SuggestionKind.newGrades, SuggestionKind.canteen]);
    });

    test('最近四周有三周在这个时段用过付款码：理由换成常在几点用（取中位时刻）', () {
      final now = _at(12);
      final log = [
        UsageEvent(UsageAction.open, 'payCode', DateTime(2026, 11, 25, 11, 40)),
        UsageEvent(UsageAction.open, 'payCode', DateTime(2026, 11, 18, 11, 50)),
        UsageEvent(UsageAction.open, 'payCode', DateTime(2026, 11, 11, 12, 10)),
      ];
      final shown = rank([payCodeRule(now, _l10n)!], log, now, _l10n);
      expect(shown.single.reason, '常在 11:50 用');

      // 只有两周：还算不上习惯。
      expect(rank([payCodeRule(now, _l10n)!], log.take(2).toList(), now, _l10n).single.reason, '饭点');
    });
  });

  group('规则', () {
    test('地点对到教学楼：只认唯一的一栋', () {
      final buildings = [
        _building('立德楼', 12),
        _building('公共教学二楼', 31),
        _building('明德商学楼', 3),
        _building('明德法学楼', 4),
      ];
      expect(buildingFor('立德807', buildings)?.name, '立德楼');
      expect(buildingFor('公共教学二楼2101', buildings)?.name, '公共教学二楼');
      expect(buildingFor('明德主楼0301', buildings), isNull);
      expect(buildingFor('国学楼226', buildings), isNull);
    });

    test('两节课之间空出一小时以上：推下一节那栋楼此刻空着几间，说到大节结束', () {
      final now = _at(10, 30);
      final day = DateTime(2026, 12, 2);
      final outlook = ScheduleOutlook(allDay: const [], remaining: const [], days: [
        ScheduleDay(day: day, events: [_lesson('并行计算', '立德807', _at(8)), _lesson('数据库', '公共教学二楼2101', _at(14))]),
      ]);
      final (_, next) = classGap(outlook, now)!;
      expect(next.title, '数据库');

      final rooms = FreeRoomsNow(
        period: const RoomPeriod(name: '第三大节', smallPeriods: '05,06', start: 1000, end: 1135),
        total: 43,
        best: _building('公共教学二楼', 31),
        buildings: [_building('立德楼', 12), _building('公共教学二楼', 31)],
      );
      final card = freeRoomsRule(next, rooms, now, _l10n)!;
      expect(card.reason, '空到 11:35');
      expect((card.body as FigureBody).name, '公共教学二楼');
      expect((card.body as FigureBody).figure, '31');

      // 课间不到一小时：不推。
      final tight = ScheduleOutlook(allDay: const [], remaining: const [], days: [
        ScheduleDay(day: day, events: [_lesson('并行计算', '立德807', _at(9, 0)), _lesson('数据库', '立德807', _at(11))]),
      ]);
      expect(classGap(tight, now), isNull);
    });

    test('余额按最近 7 天的日均花销只够 3 天以内才推', () {
      final now = _at(12);
      final trades = [
        for (var d = 0; d < 7; d++)
          Trade(merchant: '东区食堂一层', kind: '持卡人消费', amount: -1000, at: now.subtract(Duration(days: d, hours: 1)), terminal: ''),
      ];
      CardAccount account(int cents) => CardAccount(
            balance: cents,
            statusLabel: '正常',
            validUntil: DateTime(2030),
            lastTradeAt: null,
            serial: 'x',
            holder: 'x',
            kind: 'x',
          );
      final card = balanceDaysRule(account(2350), trades, now, _l10n)!;
      expect(card.reason, '只够 2 天');
      expect((card.body as FigureBody).figure, '23.50');
      expect(balanceDaysRule(account(5000), trades, now, _l10n), isNull);
    });

    test('常去的食堂：流水的商户名对上去掉校区的食堂名', () {
      final trades = [
        for (var i = 0; i < 3; i++)
          Trade(merchant: '东区食堂一层', kind: '持卡人消费', amount: -1200, at: _at(12), terminal: ''),
        Trade(merchant: '西区食堂二层', kind: '持卡人消费', amount: -1200, at: _at(12), terminal: ''),
      ];
      const canteens = [
        CanteenPlace(name: '中关村东区食堂', current: 100, peak: 300),
        CanteenPlace(name: '中关村西区食堂', current: 50, peak: 300),
      ];
      expect(usualCanteen(trades, canteens), '中关村东区食堂');
    });

    test('付款码只在饭点、用水码只在 21 点以后', () {
      expect(payCodeRule(_at(12), _l10n), isNotNull);
      expect(payCodeRule(_at(15), _l10n), isNull);
      expect(waterCodeRule(_at(21, 30), _l10n), isNotNull);
      expect(waterCodeRule(_at(20), _l10n), isNull);
    });
  });

  group('习惯快捷卡', () {
    test('刚装、没有记录：饭点给付款码与食堂，上课时段给课表与空教室', () {
      expect(habitShortcuts(const [], _at(12), _l10n).map((s) => (s.body as QuickBody).name), ['校园码', '食堂热度']);
      expect(habitShortcuts(const [], _at(15), _l10n).map((s) => (s.body as QuickBody).name), ['今天的日程', '空闲教室']);
    });

    test('这个时段常打开的功能排前面，理由写常在这个点用', () {
      final now = _at(15);
      final log = [
        for (var d = 1; d <= 3; d++) UsageEvent(UsageAction.open, 'repair', now.subtract(Duration(days: d * 7))),
      ];
      final shortcuts = habitShortcuts(log, now, _l10n);
      expect(shortcuts.first.reason, '常在这个点用');
      expect(shortcuts, hasLength(2));
    });
  });

  group('磁贴', () {
    Future<ProviderContainer> show(WidgetTester tester, List<Suggestion> Function(L10n) cards,
        {bool editing = false}) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final layout = jsonEncode([
        const TileSlot(key: 's', members: ['suggestions'], rect: GridRect('s', 0, 0, 4, 2)).toJson(),
      ]);
      await tester.pumpWidget(ProviderScope(
        retry: (_, _) => null,
        overrides: [
          preferencesProvider.overrideWithValue(_Prefs({todayTilesKey: layout})),
          sourceClockProvider.overrideWithValue(() => _at(15)),
          suggestionsSampleProvider.overrideWithValue(cards),
        ],
        child: MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(Brightness.light),
          home: Scaffold(
            body: ListView(padding: const EdgeInsets.all(20), children: [
              TileBoard(nav: TodayNav(openCard: () {}, openTimetable: () {}), editing: editing, onEdit: () {}),
            ]),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(tester.element(find.byType(TileBoard)));
    }

    List<Suggestion> two(L10n l10n) => [
          Suggestion(
            kind: SuggestionKind.freeRooms,
            reason: l10n.suggestFreeUntil('15:50'),
            body: FigureBody(name: '公共教学二楼', figure: '31', unit: l10n.suggestRoomsFree),
            urgency: 1,
            open: (_, _) async {},
          ),
          Suggestion(
            kind: SuggestionKind.payCode,
            reason: l10n.suggestMealTime,
            body: QuickBody(icon: Icons.qr_code_2_rounded, name: l10n.cardPayCode),
            urgency: 1,
            open: (_, _) async {},
          ),
        ];

    testWidgets('两张并排的卡，中间隔网格的间距；只有一张时铺满', (tester) async {
      await show(tester, two);
      expect(find.text('空到 15:50'), findsOneWidget);
      expect(find.text('校园码'), findsOneWidget);
      final left = tester.getRect(find.ancestor(of: find.text('空到 15:50'), matching: find.byType(Material)).first);
      final right = tester.getRect(find.ancestor(of: find.text('校园码'), matching: find.byType(Material)).first);
      expect(right.left - left.right, closeTo(10, 0.01));
      expect(left.width, closeTo(right.width, 0.01));
    });

    testWidgets('一张时铺满整块', (tester) async {
      await show(tester, (l10n) => two(l10n).take(1).toList());
      final card = tester.getRect(find.ancestor(of: find.text('空到 15:50'), matching: find.byType(Material)).first);
      expect(card.width, closeTo(390 - 40, 0.01));
    });

    testWidgets('长按一张卡：标题是这一类，减少、关闭此类建议；已减少时打勾，再点恢复', (tester) async {
      final container = await show(tester, two);
      await tester.longPress(find.text('空到 15:50'));
      await tester.pumpAndSettle();
      expect(find.text('空教室'), findsOneWidget);
      expect(find.text('关闭此类建议'), findsOneWidget);
      expect(find.text('建议设置'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      await tester.tap(find.text('减少此类建议'));
      await tester.pumpAndSettle();
      expect(container.read(todaySettingsProvider).level(SuggestionKind.freeRooms), SuggestLevel.less);
      expect(find.text('已减少「空教室」建议'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(container.read(todaySettingsProvider).level(SuggestionKind.freeRooms), SuggestLevel.normal);
      await tester.longPress(find.text('空到 15:50'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('减少此类建议'));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('空到 15:50'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await tester.tap(find.text('减少此类建议'));
      await tester.pumpAndSettle();
      expect(container.read(todaySettingsProvider).level(SuggestionKind.freeRooms), SuggestLevel.normal);
      expect(find.text('已恢复「空教室」建议'), findsOneWidget);
    });

    testWidgets('长按选「建议设置」：进设置 › 今天 › 建议内容，返回先回到今天', (tester) async {
      await show(tester, two);
      await tester.longPress(find.text('校园码'));
      await tester.pumpAndSettle();
      expect(find.text('校园码'), findsNWidgets(2));
      await tester.tap(find.text('建议设置'));
      await tester.pumpAndSettle();
      expect(find.text('建议内容'), findsOneWidget);
      expect(find.text('设为「减少」的类别仅在没有其他建议时显示。长按建议卡片也可更改。'), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.text('按使用习惯推荐'), findsOneWidget);
    });

    testWidgets('编辑时点「建议」：打开设置 › 今天', (tester) async {
      await show(tester, two, editing: true);
      await tester.tap(find.text('空到 15:50'));
      await tester.pumpAndSettle();
      expect(find.text('显示新成绩分数'), findsOneWidget);
    });
  });
}
