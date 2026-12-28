import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/today_settings.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/canteen.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/ui/canteen/canteen_page.dart';

import 'support/fills.dart';
import 'support/reminders.dart' show MemoryPrefs;

class _FakeCanteens extends CanteenRepository {
  @override
  Future<CanteenBoard> canteens(Campus campus) async =>
      CanteenBoard.fromJson(_overview);

  @override
  Future<CanteenBoard> floors(String canteen) async =>
      CanteenBoard.fromJson(_detail);
}

/// 2026-11-29 从 cardview.ruc.edu.cn 取下的回包（截取）。这个接口不带个人信息。
const _overview = {
  'windowStart': '14:20',
  'windowEnd': '14:50',
  'updateTime': '2026-11-29 14:58:39',
  'list': [
    {
      'canteenName': '中关村东区食堂',
      'floorCount': 2,
      'historyPeak': 827,
      'currentConsume': 11,
      'heat': '0.71',
    },
    {
      'canteenName': '通州丰园食堂',
      'floorCount': 5,
      'historyPeak': 288,
      'currentConsume': 5,
      'heat': '1.12',
    },
  ],
};

const _detail = {
  'windowStart': '14:20',
  'windowEnd': '14:50',
  'updateTime': '2026-11-29 14:59:07',
  'canteenName': '中关村东区食堂',
  'list': [
    {
      'floorName': '中关村东区食堂一层',
      'currentConsume': 4,
      'historyPeak': 507,
      'seatNum': 800,
      'heat': '0.5',
    },
  ],
};

void main() {
  test('食堂一览与各层是同一种形状', () {
    final board = CanteenBoard.fromJson(_overview);
    expect(board.windowStart, '14:20');
    expect(board.updatedAt, DateTime(2026, 11, 29, 14, 58, 39));
    expect(board.places.map((p) => p.name), ['中关村东区食堂', '通州丰园食堂']);

    final floors = CanteenBoard.fromJson(_detail);
    expect(floors.places.single.name, '中关村东区食堂一层');
    expect(floors.places.single.current, 4);
  });

  test('拥挤程度照网页按此刻人数占历史峰值分档', () {
    Crowding level(int current, int peak) =>
        CanteenPlace(name: '', current: current, peak: peak).crowding;
    expect(level(0, 0), Crowding.relaxed);
    expect(level(29, 100), Crowding.relaxed);
    expect(level(30, 100), Crowding.moderate);
    expect(level(60, 100), Crowding.crowded);
    expect(level(90, 100), Crowding.packed);
    expect(level(120, 100), Crowding.packed);
  });

  test('人数不是整数就是形状变了', () {
    expect(
      () => CanteenPlace.fromJson({
        'canteenName': 'x',
        'currentConsume': '1',
        'historyPeak': 2,
      }),
      throwsFormatException,
    );
  });

  Future<void> show(WidgetTester tester, {MemoryPrefs? prefs}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          preferencesProvider.overrideWithValue(prefs ?? MemoryPrefs()),
          canteenRepositoryProvider.overrideWithValue(_FakeCanteens()),
        ],
        child: MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          builder: fillsHost,
          theme: rucTheme(Brightness.light),
          home: const CanteenPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('应用能往每个食堂、每一层里放东西', (tester) async {
    await installFills(tester);
    await show(tester);
    await expectFills(tester, 'canteens', n: 4);
    await tester.tap(find.text('中关村东区食堂').first);
    await tester.pumpAndSettle();
    await expectFills(tester, 'canteen-floors');
    expect(tester.widgetList(find.text('后')).length, greaterThan(4));
  });

  testWidgets('食堂热度：按校区列出，点开看各层', (tester) async {
    await show(tester);

    expect(find.text('中关村校区'), findsOneWidget);
    expect(find.text('中关村东区食堂'), findsNWidgets(2));
    expect(find.text('14:20–14:50 消费人数 · 14:58 更新'), findsOneWidget);

    await tester.tap(find.text('中关村东区食堂').first);
    await tester.pumpAndSettle();
    // 两个校区用的是同一份样本，同名的那一行一起展开。
    expect(find.text('一层'), findsNWidgets(2));
  });

  testWidgets('常在的校区排在前面', (tester) async {
    await show(tester, prefs: MemoryPrefs({TodaySettingsKeys.campus: 'tongzhou'}));
    double top(String campus) => tester.getTopLeft(find.text(campus)).dy;
    expect(top('通州校区'), lessThan(top('中关村校区')));
  });
}
