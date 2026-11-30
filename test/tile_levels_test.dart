import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/portal/service_app.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/ui/today/tiles/tile_board.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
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
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> setStringList(String key, List<String> value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('磁贴不该用到 ${invocation.memberName}');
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

Notice _notice(bool read) => Notice(
      id: 1,
      articleId: 1,
      title: '图书馆寒假开放时间调整',
      org: '图书馆',
      publishedAt: DateTime(2026, 11, 27),
      pinned: false,
      read: read,
      external: null,
    );

/// 一块叠放：通知在上、余额在下，四格宽两格高。
Future<void> _show(WidgetTester tester,
    {required int balance,
    required bool unread,
    List<String> members = const ['notices', 'balance'],
    Map<String, Object> prefs = const {},
    bool editing = false}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final layout = jsonEncode([
    TileSlot(key: 'pair', members: members, rect: const GridRect('pair', 0, 0, 4, 2)).toJson(),
  ]);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(_Prefs({todayTilesKey: layout, ...prefs})),
      cardAccountProvider.overrideWith((ref) async => _account(balance)),
      monthTradesProvider.overrideWith((ref, _) async => const []),
      serviceAppsProvider.overrideWith((ref) async => [
            ServiceApp(
              id: 42,
              name: '研究生请假',
              url: Uri.parse('https://example.invalid/leave'),
              online: true,
              icon: Uri.parse('https://example.invalid/icon.png'),
              clicks: 0,
              favorite: false,
              categories: const [],
              mode: '',
              allowed: true,
            ),
          ]),
      noticePreviewProvider.overrideWith(
          (ref) async => NoticePage(items: [_notice(!unread)], total: 1)),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TileBoard(
              nav: TodayNav(openCard: () {}, openTimetable: () {}),
              editing: editing,
              onEdit: () {},
            ),
          ],
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

/// 那段字此刻用的主题：紧急的那一层换成了反色。
RucColors _colorsAt(WidgetTester tester, String text) =>
    Theme.of(tester.element(find.text(text))).extension<RucColors>()!;

void main() {
  testWidgets('叠放停在最要紧的一层：余额不够一顿饭，翻到余额、整块反色', (tester) async {
    await _show(tester, balance: 430, unread: true);

    expect(find.text('¥4.30'), findsOneWidget);
    expect(find.text('图书馆寒假开放时间调整'), findsNothing);
    expect(_colorsAt(tester, '¥4.30').surface, RucColors.light.textPrimary);
  });

  testWidgets('都不要紧时停在第一层，余额照常是红底', (tester) async {
    await _show(tester, balance: 8630, unread: false);

    expect(find.text('图书馆寒假开放时间调整'), findsOneWidget);
    expect(find.text('¥86.30'), findsNothing);
  });

  testWidgets('手动翻过的一层保持住', (tester) async {
    await _show(tester, balance: 430, unread: true);

    await tester.fling(find.text('¥4.30'), const Offset(300, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('图书馆寒假开放时间调整'), findsOneWidget);

    // 一分钟后重新算轻重：还是那件事，不翻回去。
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('图书馆寒假开放时间调整'), findsOneWidget);
  });

  testWidgets('没放余额、余额又紧急：叠放不插进别的磁贴', (tester) async {
    await _show(tester, balance: 430, unread: false, members: ['notices', 'grades']);

    expect(find.text('¥4.30'), findsNothing);
    expect(find.text('图书馆寒假开放时间调整'), findsOneWidget);
  });

  testWidgets('旧版存的叠放开关里还有「显示建议」：读到就不管它', (tester) async {
    await _show(tester,
        balance: 430,
        unread: false,
        prefs: {todayStacksKey: jsonEncode({'pair': {'rotate': false, 'suggest': true}})});

    // 关了智能轮换：余额再紧急也停在第一层。
    expect(find.text('图书馆寒假开放时间调整'), findsOneWidget);
    expect(find.text('¥4.30'), findsNothing);
  });

  testWidgets('学校服务固定过来：名字取自服务清单；清单里没有了就说明', (tester) async {
    await _show(tester, balance: 8630, unread: false, members: ['service:42', 'service:7']);

    expect(find.text('研究生请假'), findsOneWidget);
    await tester.fling(find.text('研究生请假'), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('该服务已下线'), findsOneWidget);
  });

  testWidgets('阈值跟着这块的设置：余额 ¥15 默认提醒，关了提醒就是平常', (tester) async {
    await _show(tester, balance: 1500, unread: false, members: ['balance']);
    // 默认低于 ¥20 提醒：标签变成人大红。
    final label = tester.widget<Text>(find.text('一卡通'));
    expect(label.style?.fontWeight, FontWeight.w700);

    await _show(tester,
        balance: 1500,
        unread: false,
        members: ['balance'],
        prefs: {todayTileConfigKey: jsonEncode({'pair|balance': {'alertBelow': 'off'}})});
    expect(tester.widget<Text>(find.text('一卡通')).style?.fontWeight, FontWeight.w500);
  });

  testWidgets('编辑时点有设置的磁贴：弹出设置，改了马上生效', (tester) async {
    await _show(tester, balance: 1500, unread: false, members: ['balance'], editing: true);

    await tester.tap(find.text('¥15.00'));
    await tester.pumpAndSettle();
    expect(find.text('提醒阈值'), findsOneWidget);

    await tester.ensureVisible(find.text('关闭提醒'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭提醒'));
    await tester.pumpAndSettle();
    // 预览与网格里的那块都不再提醒：没有哪个「一卡通」还是提醒时的粗体。
    // （面板标题也叫「一卡通」，是标题字重，不算。）
    expect(
      tester.widgetList<Text>(find.text('一卡通')).map((t) => t.style?.fontWeight),
      isNot(contains(FontWeight.w700)),
    );
  });
}
