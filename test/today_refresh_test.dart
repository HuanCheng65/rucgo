import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/grade_watch.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/ui/today/tiles/tile_contents.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/ui/today/today_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只记在内存里的设置存储。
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
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('今天页不该用到 ${invocation.memberName}');
}

CardAccount _account(int cents) => CardAccount(
      balance: cents,
      statusLabel: '正常',
      validUntil: DateTime(2030),
      lastTradeAt: null,
      serial: 'x',
      holder: 'x',
      kind: 'x',
    );

HallApplication _application(int id, String name) => HallApplication(
      instId: id,
      appId: 1,
      name: name,
      status: 0,
      statusText: '审批中',
      node: '审批人',
      created: DateTime(2026, 11, 20),
      finished: null,
      viewPage: Uri.parse('https://example.invalid/$id'),
      thirdParty: false,
    );

/// 测试里不取的：没放在页面上，取不到也不紧急，一览与叠放都不提它们。
Future<T> _skipped<T>(Ref ref) => Future.error(StateError('测试里不取'));

void main() {
  testWidgets('下拉刷新：新数据到之前旧数据一直在，到了再换上，转圈等全部结束才收', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // 余额直接联网；我的申请是从申请列表算出来的，刷新的是它的源头。
    final layout = jsonEncode([
      const TileSlot(key: 'b', members: ['balance'], rect: GridRect('b', 0, 0, 2, 2)).toJson(),
      const TileSlot(key: 'a', members: ['applications'], rect: GridRect('a', 2, 0, 2, 2))
          .toJson(),
    ]);
    // 第一次立刻给，之后的由测试决定什么时候给。
    var accountCalls = 0;
    final nextAccount = Completer<CardAccount>();
    var hallCalls = 0;
    final nextApplications = Completer<List<HallApplication>>();

    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(_Prefs({todayTilesKey: layout})),
        cardAccountProvider.overrideWith((ref) =>
            accountCalls++ == 0 ? Future.value(_account(1000)) : nextAccount.future),
        hallApplicationsProvider.overrideWith((ref) => hallCalls++ == 0
            ? Future.value([_application(1, '研究生请假')])
            : nextApplications.future),
        monthTradesProvider.overrideWith((ref, _) async => const []),
        termCalendarProvider.overrideWith(_skipped),
        scheduleOutlookProvider.overrideWith(_skipped),
        myReservationsProvider.overrideWith(_skipped),
        dormPowerProvider.overrideWith(_skipped),
        noticePreviewProvider.overrideWith(_skipped),
        newGradesProvider.overrideWith(_skipped),
        accountProvider.overrideWith(_skipped),
        avatarProvider.overrideWith(_skipped),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: TodayPage(nav: TodayNav(openCard: () {}, openTimetable: () {})),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('¥10.00'), findsOneWidget);
    expect(find.text('研究生请假'), findsOneWidget);

    await tester.fling(find.text('¥10.00'), const Offset(0, 400), 1000);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // 正在重取：两块都还是旧的，没有闪回占位。
    expect(accountCalls, 2);
    expect(hallCalls, 2);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    expect(find.text('¥10.00'), findsOneWidget);
    expect(find.text('研究生请假'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is TileState), findsNothing);

    // 只到了一份：转圈还在。
    nextAccount.complete(_account(2550));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('¥25.50'), findsOneWidget);
    expect(find.text('研究生请假'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);

    nextApplications.complete([_application(2, '在校证明')]);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('在校证明'), findsOneWidget);
    expect(find.text('研究生请假'), findsNothing);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });
}
