import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/sports.dart';
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/ui/sports/sports_page.dart';

import 'support/fills.dart';

/// 泳池回包的样子：形状与前两天、今天的数照 2026-11-30 01:50 实测，后面几天的数是编的。
Map<String, dynamic> _pool() => {
      'code': 200,
      'message': 'OK',
      'data': {
        'todayCount': 4,
        'inCount': 2,
        'todayData': [
          {'time': '01', 'inNum': 4, 'outNum': 2},
        ],
        'weekData': [
          for (final (w, n) in [('3', 399), ('4', 390), ('5', 402), ('6', 366), ('7', 310), ('1', 305)])
            {'time': w, 'inNum': n, 'outNum': n + 3},
        ],
        'fitnessNum': null,
        'swimNum': null,
      },
    };

void main() {
  final now = DateTime(2026, 11, 30, 1, 50);
  final pool = trafficSites.firstWhere((s) => s.id == 6);

  test('在馆、今日人次、逐小时；前几天按星期排到具体日子', () {
    final t = SiteTraffic.fromJson(pool, _pool(), now);
    expect(t.inside, 2);
    expect(t.today, 4);
    expect(t.hours[1]!.inNum, 4);
    expect(t.days.first.$1, DateTime(2026, 11, 24));
    expect(t.days.last.$1, DateTime(2026, 11, 29));
    expect(t.days.last.$2.inNum, 305);
  });

  test('今天还没人进出：在馆与今日人次是 null，不当成 0', () {
    final body = _pool();
    (body['data'] as Map)
      ..['todayCount'] = null
      ..['inCount'] = null
      ..['todayData'] = null;
    final t = SiteTraffic.fromJson(pool, body, now);
    expect(t.inside, isNull);
    expect(t.today, isNull);
    expect(t.hours, isEmpty);
  });

  test('最后一天落在今天或之前最近的那个星期几：白天要是连今天也给了，照样对得上', () {
    // 12 月 1 日周二：最后一天标着周日（1），就是 11 月 29 日。
    final t = SiteTraffic.fromJson(pool, _pool(), DateTime(2026, 12, 1, 9));
    expect(t.days.last.$1, DateTime(2026, 11, 29));
  });

  test('几天不连续就报错，不悄悄错位', () {
    final body = _pool();
    ((body['data'] as Map)['weekData'] as List)[2] = {'time': '2', 'inNum': 1, 'outNum': 1};
    expect(() => SiteTraffic.fromJson(pool, body, now), throwsFormatException);
  });

  test('服务端报错照原样抛', () {
    expect(() => SiteTraffic.fromJson(pool, {'code': 400, 'message': '请求参数错误', 'data': ''}, now),
        throwsFormatException);
  });

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        venueTrafficProvider.overrideWith((ref) async => [
              SiteTraffic(site: trafficSites[0], inside: 46, today: 312, hours: const {}, days: const []),
              SiteTraffic(site: trafficSites[1], inside: null, today: null, hours: const {}, days: const []),
            ]),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        builder: fillsHost,
        theme: rucTheme(Brightness.light),
        home: const SportsPage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('应用能往每个场地里放东西', (tester) async {
    await installFills(tester);
    await show(tester);
    await expectFills(tester, 'venues', n: 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('场馆页：每个场地一行，写在馆人数；没人进出的写「今日暂无进出」', (tester) async {
    await show(tester);
    expect(find.text('健身房'), findsOneWidget);
    expect(find.text('46'), findsOneWidget);
    expect(find.text('世纪馆 · 今日 312 人次'), findsOneWidget);
    expect(find.text('游泳馆 · 今日暂无进出'), findsOneWidget);
    expect(find.text('预约场地'), findsOneWidget);

    await tester.tap(find.text('健身房'));
    await tester.pumpAndSettle();
    expect(find.text('此刻在馆'), findsOneWidget);
    // 页面开着的定时器要在测试结束前撤掉。
    await tester.pumpWidget(const SizedBox());
  });
}
