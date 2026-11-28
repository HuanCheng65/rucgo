import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/booking/booking_repository.dart';
import 'package:rucgo/systems/downloads.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/ui/app_context.dart';
import 'package:rucgo/ui/card/bill_page.dart';
import 'package:rucgo/ui/card/card_page.dart';
import 'package:rucgo/ui/card/electricity_page.dart';
import 'package:rucgo/ui/card/pay_code_page.dart';
import 'package:rucgo/ui/card/trades_page.dart';
import 'package:rucgo/ui/card/water_code_sheet.dart';

/// 校园卡各页用样本数据渲染一遍，守住两件事：手机宽度下不溢出、不抛异常，以及
/// 关键的数字确实摆出来了。
///
/// 测试环境没有中文字体，字都画成方块，**看不出好不好看**，只看得出放不放得下。

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

/// 这些页面只碰校园卡仓库；其余依赖用不到，调用了就说明页面越界了。
class _Unused implements SessionStore, SessionManager, PortalRepository,
    BookingRepository, GraduateRepository, Downloads {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('校园卡页面不该用到 ${invocation.memberName}');
}

class _FakeCard implements SmartcardRepository {
  _FakeCard({this.dorm});

  MyDorm? dorm;
  final _bill = _fixture('smartcard_bill');
  final _rooms = _fixture('smartcard_dorm');

  @override
  Future<CardAccount> account() async =>
      CardAccount.fromJson(_fixture('smartcard_home')['data']);

  @override
  Future<List<Trade>> trades({
    required DateTime from,
    required DateTime to,
    TradeKind kind = TradeKind.all,
  }) async =>
      parseTrades(_fixture('smartcard_trades'));

  @override
  Future<BillMonths> billMonths() async => BillMonths.fromJson(_bill['open']);

  @override
  Future<MonthlyBill> monthlyBill(String month) async =>
      MonthlyBill.fromJson(_bill['month']);

  @override
  Future<List<MonthlyTotal>> monthlyTotals(List<String> months) async =>
      parseHalfYear(_bill['halfYear']);

  @override
  Future<WaterCode?> waterCode(DateTime today) async => null;

  @override
  Future<String> applyWaterCode(DateTime today) async => '482037';

  @override
  Future<PayCode> payCode() async =>
      PayCode.fromJson(_fixture('smartcard_paycode'));

  @override
  Future<List<DormBuilding>> buildings() async =>
      parseBuildings(_rooms['buildings']);

  @override
  Future<List<String>> floors(DormBuilding building) async =>
      parseFloors(_rooms['floors']);

  @override
  Future<List<DormRoom>> rooms(DormBuilding building, String floor) async =>
      parseRooms(_rooms['rooms']);

  @override
  Future<Electricity> electricity(DormBuilding building, DormRoom room) async =>
      Electricity.fromJson(_rooms['electricity']);

  @override
  Future<MyDorm?> myDorm() async => dorm;

  @override
  Future<void> setMyDorm(MyDorm dorm) async => this.dorm = dorm;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
}

AppContext _app(_FakeCard card) {
  final unused = _Unused();
  return AppContext(
    store: unused,
    sessions: unused,
    portal: unused,
    booking: unused,
    graduate: unused,
    smartcard: card,
    downloads: unused,
  );
}

MyDorm _myDorm() {
  final rooms = _fixture('smartcard_dorm');
  return MyDorm(
    building: parseBuildings(rooms['buildings']).first,
    room: parseRooms(rooms['rooms']).last,
  );
}

Future<void> _show(WidgetTester tester, Widget page,
    {Brightness brightness = Brightness.light}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    locale: const Locale('zh'),
    theme: rucTheme(brightness),
    home: page,
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUp(() {
    // 付款码页会去关截屏、调亮度。测试里没有原生那一半，接住就行。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('rucgo/window'),
            (_) async => null);
  });

  for (final brightness in Brightness.values) {
    testWidgets('校园卡页（${brightness.name}）', (tester) async {
      await _show(
          tester,
          Scaffold(body: CardPage(app: _app(_FakeCard(dorm: _myDorm())))),
          brightness: brightness);

      expect(find.text('¥4.30'), findsOneWidget);
      // 本月支出由流水里的支出相加：样本四笔里三笔是支出。
      expect(find.text('−¥24.86'), findsOneWidget);
      expect(find.text('知行1浴室'), findsOneWidget);
    });
  }

  testWidgets('没选过宿舍时电量那张请人去选', (tester) async {
    await _show(tester, Scaffold(body: CardPage(app: _app(_FakeCard()))));

    expect(find.text('选择宿舍'), findsOneWidget);
  });

  testWidgets('付款码', (tester) async {
    await _show(tester, PayCodePage(app: _app(_FakeCard())));

    expect(find.text('¥4.30'), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('用水码：没申请过就给一个按钮，申请后亮出码', (tester) async {
    await _show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () =>
                        WaterCodeSheet.open(context, _app(_FakeCard())),
                    child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('申请今天的用水码'));
    await tester.pumpAndSettle();

    expect(find.text('4'), findsOneWidget);
    expect(find.text('今天 23:59 前有效'), findsOneWidget);
  });

  testWidgets('流水', (tester) async {
    await _show(tester, TradesPage(app: _app(_FakeCard())));

    expect(find.text('二层西厅'), findsOneWidget);
    expect(find.text('+10.00'), findsOneWidget);
  });

  testWidgets('账单', (tester) async {
    await _show(tester, BillPage(app: _app(_FakeCard())));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('¥65.55'), findsOneWidget);
    expect(find.text('餐饮'), findsOneWidget);
  });

  testWidgets('电费', (tester) async {
    await _show(tester, ElectricityPage(app: _app(_FakeCard(dorm: _myDorm()))));

    expect(find.text('知行1号楼 532'), findsOneWidget);
  });

  testWidgets('选宿舍：楼 → 层 → 房间，选中就看到电量', (tester) async {
    final card = _FakeCard();
    await _show(tester, DormPickerPage(app: _app(card)));

    await tester.tap(find.text('知行1号楼'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('532'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('就是这间'));
    await tester.pumpAndSettle();

    expect(card.dorm?.room.id, '知行1号楼-532');
  });
}
