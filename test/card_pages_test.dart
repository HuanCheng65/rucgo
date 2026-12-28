import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' show DioException, RequestOptions;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/motion.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/auth.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/ui/card/bill_page.dart';
import 'package:rucgo/ui/card/card_page.dart';
import 'package:rucgo/ui/card/electricity_page.dart';
import 'package:rucgo/ui/card/card_manage_sheets.dart';
import 'package:rucgo/ui/card/fee_sheets.dart';
import 'package:rucgo/ui/card/pay_code_page.dart';
import 'package:rucgo/ui/card/trades_page.dart';
import 'package:rucgo/ui/card/water_code_sheet.dart';

import 'support/auth.dart';
import 'support/reminders.dart' show MemoryPrefs;
import 'support/settings.dart';
import 'support/fills.dart';

/// 校园卡各页用样本数据渲染一遍，守住两件事：手机宽度下不溢出、不抛异常，以及
/// 关键的数字确实摆出来了。
///
/// 测试环境没有中文字体，字都画成方块，**看不出好不好看**，只看得出放不放得下。

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

class _FakeCard implements SmartcardRepository {
  _FakeCard({this.dorm, this.expired = false});

  MyDorm? dorm;

  /// 为真时取余额抛「会话失效」，像登录过期了一样。
  bool expired;

  /// 取过几次余额。
  int accountCalls = 0;
  final _bill = _fixture('smartcard_bill');
  final _rooms = _fixture('smartcard_dorm');

  @override
  Future<CardAccount> account() async {
    accountCalls++;
    if (expired) {
      throw SessionExpired(smartcardSystem, smartcardEntry, smartcardEntry);
    }
    return CardAccount.fromJson(_fixture('smartcard_home')['data']);
  }

  @override
  Future<List<Trade>> trades({
    required DateTime from,
    required DateTime to,
    TradeKind kind = TradeKind.all,
  }) async {
    tradeMonths.add(from.month);
    if (tradeError case final error?) throw error;
    return tradesOf?.call(from) ?? parseTrades(_fixture('smartcard_trades'));
  }

  /// 取过哪几个月的流水，按先后。
  final tradeMonths = <int>[];
  Object? tradeError;

  /// 各月的流水换成这个给的；为空时每个月都是样本那几笔。
  List<Trade> Function(DateTime from)? tradesOf;

  @override
  Future<BillMonths> billMonths() async {
    billCalls++;
    return BillMonths.fromJson(_bill['open']);
  }

  int billCalls = 0;

  @override
  Future<MonthlyBill> monthlyBill(String month) async =>
      MonthlyBill.fromJson(_bill['month']);

  @override
  Future<List<MonthlyTotal>> monthlyTotals(List<String> months) async =>
      parseHalfYear(_bill['halfYear']);

  /// 今天申请到的码。申请之后再取当天记录，就是这一个。
  WaterCode? water;

  @override
  Future<WaterCode?> waterCode(DateTime today) async => water;

  @override
  Future<String> applyWaterCode(DateTime today) async {
    water = WaterCode(code: '482037', issuedAt: today, used: false);
    return water!.code;
  }

  @override
  Future<PayCode> payCode() async {
    codeCalls++;
    if (codeHold case final hold?) await hold.future;
    if (codeError case final error?) throw error;
    return PayCode.fromJson(_fixture('smartcard_paycode'));
  }

  int codeCalls = 0;
  Completer<void>? codeHold;
  Object? codeError;

  /// 下一次问「被扫了没有」时的回答。为空就是还没人扫。
  PayStatus? nextStatus;

  @override
  Future<PayStatus> payStatus(PayCode code) async {
    statusCalls++;
    if (statusError case final error?) throw error;
    return nextStatus ?? PayStatus.fromJson(_fixture('smartcard_paystatus')['pending']);
  }

  /// 问过几次「被扫了没有」；[statusError] 不为空时每次都抛它。
  int statusCalls = 0;
  Object? statusError;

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
  Future<Electricity> electricity(DormBuilding building, DormRoom room) async {
    powerCalls++;
    if (powerError case final error?) throw error;
    return Electricity.fromJson(_rooms['electricity']);
  }

  /// 查过几次电量。
  int powerCalls = 0;
  Object? powerError;

  @override
  Future<MyDorm?> myDorm() async => dorm;

  @override
  Future<void> bindDorm(MyDorm dorm) async {
    binds++;
    this.dorm = dorm;
  }

  int binds = 0;

  /// 缴费时抛的错；为空就是缴成功了。
  Object? feeError;

  /// 交上去的缴费，按先后。
  final fees = <String>[];

  /// 不为空时缴费停在这里，等它完成。
  Completer<void>? feeHold;

  @override
  Future<void> payElectricity(MyDorm dorm,
      {required int kwh, required int cents}) async {
    fees.add('电费 ${dorm.room.number} $kwh $cents');
    if (feeHold case final hold?) await hold.future;
    if (feeError case final error?) throw error;
  }

  @override
  Future<void> payNetFee(int cents) async {
    fees.add('网费 $cents');
    if (feeError case final error?) throw error;
  }

  /// 登记的银行卡；开头没有。
  final banks = <Bank, String>{};

  @override
  Future<BankCards> bankCards() async =>
      BankCards(serial: '0000000000', numbers: Map.of(banks));

  @override
  Future<void> bindBankCard(Bank bank, String number) async =>
      banks[bank] = number;

  @override
  Future<void> topUpFromBank(Bank bank, int cents, String password) async {
    fees.add('充值 ${bank.key} $cents $password');
    if (feeError case final error?) throw error;
  }

  CardHolder holder = const CardHolder(serial: '0', name: 'X', status: '正常');

  @override
  Future<CardHolder> cardHolder() async => holder;

  @override
  Future<void> reportLoss(CardHolder holder) async {
    fees.add('挂失');
    this.holder = const CardHolder(serial: '0', name: 'X', status: '挂失');
  }

  @override
  Future<void> cancelLoss(CardHolder holder) async {
    fees.add('解挂');
    this.holder = const CardHolder(serial: '0', name: 'X', status: '正常');
  }

  @override
  Future<CardQuotas> quotas() async => const CardQuotas(
        serial: '0',
        card: Quota(perPayment: 3000, daily: 10000),
        cardId: '1',
        code: Quota(perPayment: 2550, daily: 8000),
        codeId: '2',
      );

  @override
  Future<void> setCardQuota(CardQuotas current, Quota quota) async =>
      fees.add('实体卡限额 ${quota.perPayment} ${quota.daily}');

  @override
  Future<void> setCodeQuota(
          CardQuotas current, Quota quota, String password) async =>
      fees.add('校园码限额 ${quota.perPayment} ${quota.daily} $password');

  /// 样本账号没有登记照片。
  @override
  Future<File?> photo(String serial) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
}

MyDorm _myDorm() => MyDorm.fromBinding(_fixture('smartcard_dorm')['binding']);

/// 只换校园卡仓库。这些页面不该碰别的依赖，碰了就会撞上没覆盖的 provider 而抛。
Future<void> _show(WidgetTester tester, Widget page,
    {_FakeCard? card,
    Brightness brightness = Brightness.light,
    AppSettings settings = MemorySettings.defaultSettings,
    FakeAuth? auth,
    MemoryPrefs? prefs}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      smartcardRepositoryProvider.overrideWithValue(card ?? _FakeCard()),
      settingsProvider.overrideWith(() => MemorySettings(settings)),
      authGateProvider.overrideWithValue(AuthGate(auth ?? FakeAuth())),
      preferencesProvider.overrideWithValue(prefs ?? MemoryPrefs()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: fillsHost,
      locale: const Locale('zh'),
      theme: rucTheme(brightness),
      home: page,
    ),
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
      await _show(tester, const Scaffold(body: CardPage(active: true)),
          card: _FakeCard(dorm: _myDorm()), brightness: brightness);

      expect(find.text('¥4.30'), findsOneWidget);
      // 本月支出取账单的合计，与点进去的账单页是同一个数。
      expect(find.text('−¥65.55'), findsOneWidget);
      expect(find.text('知行1浴室'), findsOneWidget);
    });
  }

  testWidgets('点余额翻到官方卡面，再点翻回来', (tester) async {
    await _show(tester, const Scaffold(body: CardPage(active: true)),
        card: _FakeCard(dorm: _myDorm()));
    expect(find.text('类别 硕士生'), findsNothing);

    await tester.tap(find.text('卡面'));
    await tester.pumpAndSettle();
    expect(find.text('类别 硕士生'), findsOneWidget);
    expect(find.text('账户状态：正常'), findsOneWidget);
    expect(find.text('有效期：2029-08-10'), findsOneWidget);
    // 电量那张被推出了屏幕。
    expect(find.text('宿舍电量').hitTestable(), findsNothing);

    // 卡面放大到满宽：点它最右边也要能翻回来，不能点穿到下面去。
    final face = tester.getRect(find.text('类别 硕士生'));
    await tester.tapAt(Offset(390 - 24, face.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('类别 硕士生'), findsNothing);
    expect(find.text('¥4.30'), findsOneWidget);
  });

  testWidgets('开了卡面验证：取消就不翻，通过才翻', (tester) async {
    final auth = FakeAuth()..answer = false;
    await _show(tester, const Scaffold(body: CardPage(active: true)),
        card: _FakeCard(dorm: _myDorm()),
        settings: const AppSettings(
          theme: ThemeMode.system,
          locale: null,
          brightenPayCode: true,
          guarded: {AuthScope.cardFace},
        ),
        auth: auth);

    await tester.tap(find.text('卡面'));
    await tester.pumpAndSettle();
    expect(auth.asked, 1);
    expect(find.text('类别 硕士生'), findsNothing);

    auth.answer = true;
    await tester.tap(find.text('卡面'));
    await tester.pumpAndSettle();
    expect(auth.asked, 2);
    expect(find.text('类别 硕士生'), findsOneWidget);
  });

  testWidgets('卡面验证取消：抬起的卡直接落回，途中不缩到原大以下', (tester) async {
    await _show(tester, const Scaffold(body: CardPage(active: true)),
        card: _FakeCard(dorm: _myDorm()),
        settings: MemorySettings.defaultSettings.copyWith(guarded: {AuthScope.cardFace}),
        auth: FakeAuth()..answer = false);
    double width() => tester.getRect(find.text('¥4.30')).width;
    final rest = width();
    await tester.tap(find.text('卡面'));
    await tester.pump();
    await tester.pump(Motion.enter);
    expect(width(), greaterThan(rest));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(width(), greaterThanOrEqualTo(rest - 0.01));
    }
    await tester.pumpAndSettle();
    expect(width(), closeTo(rest, 0.01));
  });

  testWidgets('减少动态效果：翻面只淡入淡出，大小不一路长过去', (tester) async {
    await _show(
        tester,
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: const Scaffold(body: CardPage(active: true)),
          ),
        ),
        card: _FakeCard(dorm: _myDorm()));
    double below() => tester.getRect(find.text('扫一扫')).top;
    final rest = below();
    await tester.tap(find.text('卡面'));
    await tester.pump();
    final seen = <double>{};
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      seen.add(below());
    }
    expect(seen, hasLength(2));
    expect(seen.first, rest);
  });

  testWidgets('卡面翻开时切走标签页，回来已经翻回余额', (tester) async {
    final active = ValueNotifier(true);
    await _show(
        tester,
        Scaffold(
          body: ValueListenableBuilder(
            valueListenable: active,
            builder: (_, on, _) => CardPage(active: on),
          ),
        ),
        card: _FakeCard(dorm: _myDorm()));
    await tester.tap(find.text('卡面'));
    await tester.pumpAndSettle();
    expect(find.text('类别 硕士生'), findsOneWidget);

    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    expect(find.text('类别 硕士生'), findsNothing);
  });

  testWidgets('没选过宿舍时电量那张请人去选', (tester) async {
    await _show(tester, const Scaffold(body: CardPage(active: true)));

    expect(find.text('选择宿舍'), findsOneWidget);
  });

  testWidgets('付款码', (tester) async {
    await _show(tester, const PayCodePage());

    expect(find.text('¥4.30'), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);

    // 关掉页面，让还在等的那一轮轮询看到自己作废了、退出。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('付款码被扫了：码收起来，换成服务端的说法与金额', (tester) async {
    final card = _FakeCard();
    await _show(tester, const PayCodePage(), card: card);

    await tester.pump(const Duration(seconds: 4));
    expect(find.text('扫码支付'), findsNothing);

    card.nextStatus = const PayDone(
        title: '扫码支付', message: '支付成功', amount: 1250);
    await tester.pump(const Duration(seconds: 4));

    expect(find.text('扫码支付'), findsOneWidget);
    expect(find.text('¥12.50'), findsOneWidget);
    expect(find.text('重新出示'), findsOneWidget);
  });

  testWidgets('用水码：没申请过就给一个按钮，申请后亮出码', (tester) async {
    await _show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => WaterCodeSheet.open(context),
                    child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('申请今天的用水码'));
    await tester.pumpAndSettle();

    expect(find.text('4'), findsOneWidget);
    expect(find.text('今天 23:59 前有效'), findsOneWidget);
  });

  testWidgets('流水', (tester) async {
    await _show(tester, const TradesPage());

    expect(find.text('二层西厅'), findsOneWidget);
    expect(find.text('+10.00'), findsOneWidget);
  });

  testWidgets('账单', (tester) async {
    await _show(tester, const BillPage());
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('¥65.55'), findsOneWidget);
    expect(find.text('餐饮'), findsOneWidget);
  });

  testWidgets('电费', (tester) async {
    await _show(tester, const ElectricityPage(),
        card: _FakeCard(dorm: _myDorm()));

    expect(find.text('知行1号楼 532'), findsOneWidget);
  });

  Future<_FakeCard> openPowerSheet(WidgetTester tester, {Object? error, MemoryPrefs? prefs}) async {
    final card = _FakeCard(dorm: _myDorm())..feeError = error;
    await _show(tester, const ElectricityPage(), card: card, prefs: prefs);
    await tester.tap(find.text('缴电费'));
    await tester.pumpAndSettle();
    return card;
  }

  Future<void> payOneKwh(WidgetTester tester) async {
    await tester.tap(find.text('1'));
    await tester.pump();
    await tester.tap(find.text('缴费 ¥0.49'));
    await tester.pumpAndSettle();
    expect(find.text('为知行1号楼 532充值 1 kWh，从校园卡扣 ¥0.49。'), findsOneWidget);
    await tester.tap(find.text('缴费'));
    await tester.pumpAndSettle();
  }

  testWidgets('缴电费：金额按电价算，余额不够不让交', (tester) async {
    final card = await openPowerSheet(tester);

    // 0.4883 元/度 × 10 度 = ¥4.88，样本余额只有 ¥4.30。
    await tester.tap(find.text('10'));
    await tester.pumpAndSettle();
    expect(find.text('¥4.88'), findsOneWidget);
    expect(find.text('校园卡余额不足'), findsOneWidget);
    await tester.tap(find.text('缴费'));
    await tester.pumpAndSettle();
    expect(card.fees, isEmpty);

    await payOneKwh(tester);
    expect(card.fees, ['电费 532 1 49']);
    expect(find.text('已缴费'), findsOneWidget);
  });

  testWidgets('缴电费：交的途中再点、按返回都没用，只交一次', (tester) async {
    final card = await openPowerSheet(tester);
    // 交费面板拖不走，也就不画把手。
    expect(
        find.byWidgetPredicate((w) =>
            w is Container &&
            w.constraints == const BoxConstraints.tightFor(width: 36, height: 5)),
        findsNothing);
    final hold = card.feeHold = Completer<void>();
    await tester.tap(find.text('1'));
    await tester.pump();
    await tester.tap(find.text('缴费 ¥0.49'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('缴费'));
    await tester.pump();

    await tester.tap(find.byType(RucButton).last, warnIfMissed: false);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.tapAt(const Offset(195, 40));
    await tester.pump();
    expect(card.fees, hasLength(1));

    hold.complete();
    await tester.pumpAndSettle();
    expect(find.text('已缴费'), findsOneWidget);
  });

  testWidgets('充值：没登记银行卡先登记，再输密码转入', (tester) async {
    final card = _FakeCard();
    await _show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => TopUpSheet.open(context),
                    child: const Text('打开')))),
        card: card);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('先登记一张银行卡'), findsOneWidget);
    await tester.tap(find.text('工商银行'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '6212260000000000001');
    await tester.pump();
    expect(find.text('卡号有误，请检查'), findsOneWidget);
    await tester.enterText(fields.at(0), '6212260000000000000');
    await tester.enterText(fields.at(1), '6212260000000000000');
    await tester.pump();
    await tester.tap(find.text('登记'));
    await tester.pumpAndSettle();
    expect(find.text('登记工商银行卡，尾号 0000。请确认卡号无误。'), findsOneWidget);
    await tester.tap(find.text('登记').last);
    await tester.pumpAndSettle();
    expect(card.banks, {Bank.icbc: '6212260000000000000'});

    expect(find.text('从工商银行卡（尾号 0000）转入'), findsOneWidget);
    await tester.tap(find.text('¥50'));
    await tester.enterText(find.byType(TextField).last, '123456');
    await tester.pump();
    await tester.tap(find.text('充值 ¥50.00'));
    await tester.pumpAndSettle();
    expect(find.text('从工商银行卡（尾号 0000）转入 ¥50.00 到校园卡。'), findsOneWidget);
    await tester.tap(find.text('充值').last);
    await tester.pumpAndSettle();
    expect(card.fees, ['充值 gh 5000 123456']);
    expect(find.text('已充值'), findsOneWidget);
  });

  Future<_FakeCard> openSheet(
      WidgetTester tester, Future<void> Function(BuildContext) open) async {
    final card = _FakeCard();
    await _show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => open(context), child: const Text('打开')))),
        card: card);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return card;
  }

  testWidgets('挂失与解挂是一个入口，按卡的状态给按钮', (tester) async {
    final card = await openSheet(tester, CardLossSheet.open);
    expect(find.text('正常'), findsOneWidget);
    await tester.tap(find.widgetWithText(RucButton, '挂失'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('挂失').last);
    await tester.pumpAndSettle();
    expect(card.fees, ['挂失']);
    expect(find.text('已挂失'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(RucButton, '解挂'), findsOneWidget);
  });

  testWidgets('改限额：实体卡不要密码', (tester) async {
    final card = await openSheet(tester, CardQuotaSheet.open);
    expect(find.text('¥30.00'), findsOneWidget);
    // 现在的两个数已经填在框里；没改动时交不了，写明为什么。
    expect(find.widgetWithText(TextField, '30'), findsOneWidget);
    expect(find.widgetWithText(TextField, '100'), findsOneWidget);
    expect(find.text('限额未改动'), findsOneWidget);
    await tester.tap(find.widgetWithText(RucButton, '修改限额'));
    await tester.pumpAndSettle();
    expect(card.fees, isEmpty);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '50');
    await tester.enterText(fields.at(1), '200');
    await tester.pump();
    await tester.tap(find.widgetWithText(RucButton, '修改限额'));
    await tester.pumpAndSettle();
    expect(card.fees, ['实体卡限额 5000 20000']);
    expect(find.text('限额已修改'), findsOneWidget);
  });

  testWidgets('缴电费：在暂不缴费处停下就不交', (tester) async {
    final card = await openPowerSheet(tester);
    await tester.tap(find.text('1'));
    await tester.pump();
    await tester.tap(find.text('缴费 ¥0.49'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂不缴费'));
    await tester.pumpAndSettle();
    expect(card.fees, isEmpty);
  });

  testWidgets('缴电费：学校说没扣，照原话显示', (tester) async {
    await openPowerSheet(tester, error: SmartcardRefused('不在缴费期间'));
    await payOneKwh(tester);
    expect(find.text('未扣款'), findsOneWidget);
    expect(find.text('不在缴费期间'), findsOneWidget);
  });

  testWidgets('缴电费：扣款结果不明，请人先看流水，不给再交一次', (tester) async {
    await openPowerSheet(tester,
        error: FeeOutcomeUnknown(TimeoutException('扣款超时')));
    await payOneKwh(tester);
    expect(find.text('未收到结果'), findsOneWidget);
    expect(find.text('查看流水'), findsOneWidget);
    expect(find.textContaining('缴费 ¥'), findsNothing);
  });

  testWidgets('缴网费：填金额，确认后交上去', (tester) async {
    final card = _FakeCard();
    await _show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => NetFeeSheet.open(context),
                    child: const Text('打开')))),
        card: card);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '2.5');
    await tester.pump();
    await tester.tap(find.text('缴费 ¥2.50'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('缴费'));
    await tester.pumpAndSettle();
    expect(card.fees, ['网费 250']);
    expect(find.text('已缴费'), findsOneWidget);
  });

  testWidgets('选宿舍：楼 → 层 → 房间，选中就看到电量', (tester) async {
    final card = _FakeCard();
    await _show(tester, const DormPickerPage(), card: card);

    await tester.tap(find.text('知行1号楼'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('532'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设为我的宿舍'));
    await tester.pumpAndSettle();

    expect(card.dorm?.room.id, '知行1号楼-532');
  });

  testWidgets('从二级页回来不重取，数据也不闪掉', (tester) async {
    final card = _FakeCard(dorm: _myDorm());
    await _show(tester, const Scaffold(body: CardPage(active: true)), card: card);
    expect(card.accountCalls, 1);

    await tester.tap(find.text('账单').first);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(BillPage))).pop();
    await tester.pumpAndSettle();

    expect(card.accountCalls, 1);
    expect(find.text('¥4.30'), findsOneWidget);
  });

  testWidgets('登录一次，停在「需要登录」的各处一起恢复', (tester) async {
    final card = _FakeCard(dorm: _myDorm(), expired: true);
    await _show(tester, const Scaffold(body: CardPage(active: true)), card: card);
    expect(find.text('¥4.30'), findsNothing);
    expect(find.text('登录后可见'), findsWidgets);

    // 在别处完成了登录：会话恢复，登录代次加一。
    card.expired = false;
    ProviderScope.containerOf(tester.element(find.byType(CardPage)))
        .read(signInEpochProvider.notifier)
        .bump();
    await tester.pumpAndSettle();

    expect(find.text('¥4.30'), findsOneWidget);
  });

  testWidgets('应用能往每笔流水里放东西', (tester) async {
    await installFills(tester);
    await _show(tester, const TradesPage());
    await tester.pump(const Duration(milliseconds: 300));
    await expectFills(tester, 'trades');
  });

  testWidgets('改限额：换成校园码，填好的数跟着换；差什么写在按钮上面', (tester) async {
    final card = await openSheet(tester, CardQuotaSheet.open);
    await tester.tap(find.text('校园码'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '25.50'), findsOneWidget);
    expect(find.widgetWithText(TextField, '80'), findsOneWidget);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), '');
    await tester.pumpAndSettle();
    expect(find.text('请输入单次限额与每日限额'), findsOneWidget);
    await tester.enterText(fields.at(1), '90');
    await tester.pumpAndSettle();
    expect(find.text('请输入 6 位校园卡密码'), findsOneWidget);
    await tester.enterText(fields.at(2), '123456');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(RucButton, '修改限额'));
    await tester.pumpAndSettle();
    expect(card.fees, ['校园码限额 2550 9000 123456']);
  });

  testWidgets('缴电费：没选时写明差什么；缴成后记住这一档，下次先选上', (tester) async {
    final prefs = MemoryPrefs();
    await openPowerSheet(tester, prefs: prefs);
    expect(find.textContaining('请选择充值电量'), findsOneWidget);
    await payOneKwh(tester);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('缴电费'));
    await tester.pumpAndSettle();
    expect(find.text('缴费 ¥0.49'), findsOneWidget);
  });

  testWidgets('缴电费：没缴成的不记', (tester) async {
    final prefs = MemoryPrefs();
    await openPowerSheet(tester, prefs: prefs, error: SmartcardRefused('不在缴费期间'));
    await payOneKwh(tester);
    expect(prefs.values, isEmpty);
  });

  testWidgets('缴电费：缴成后自己隔一会儿重取电量，不重复扣款', (tester) async {
    final card = await openPowerSheet(tester);
    await payOneKwh(tester);
    expect(find.textContaining('到账后自动更新'), findsOneWidget);
    final before = card.powerCalls;
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(card.powerCalls, before + 1);
    // 几次之后就停，不一直查。
    await tester.pump(const Duration(minutes: 2));
    await tester.pump(const Duration(minutes: 4));
    await tester.pump(const Duration(minutes: 8));
    await tester.pump(const Duration(minutes: 30));
    expect(card.powerCalls, before + 4);
    expect(card.fees, hasLength(1));
  });

  testWidgets('缴网费：填上次的金额', (tester) async {
    await _show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => NetFeeSheet.open(context), child: const Text('打开')))),
        prefs: MemoryPrefs({'card.lastFee.net': 250}));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('缴费 ¥2.50'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入金额'), findsOneWidget);
  });

  testWidgets('充值：差什么写在按钮上面', (tester) async {
    final card = await openSheet(tester, TopUpSheet.open);
    expect(find.text('请选择银行'), findsOneWidget);
    await tester.tap(find.text('工商银行'));
    await tester.pumpAndSettle();
    expect(find.text('请输入银行卡号'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), '6212260000000000000');
    await tester.pumpAndSettle();
    expect(find.text('请再次输入银行卡号'), findsOneWidget);

    card.banks[Bank.icbc] = '6212260000000000000';
    await tester.tapAt(const Offset(195, 40));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入金额'), findsOneWidget);
    await tester.tap(find.text('¥50'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入 6 位校园卡密码'), findsOneWidget);
    expect(card.fees, isEmpty);
  });

  testWidgets('换宿舍：先选上已绑的那间；选的还是它就不去解绑', (tester) async {
    final card = _FakeCard(dorm: _myDorm());
    await _show(tester, const ElectricityPage(), card: card);
    await tester.tap(find.text('更换宿舍'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设为我的宿舍'));
    await tester.pumpAndSettle();
    expect(find.byType(DormPickerPage), findsNothing);
    expect(card.binds, 0);
  });

  testWidgets('选宿舍：查不到电量时说原因，可以重试', (tester) async {
    final card = _FakeCard()..powerError = TimeoutException('超时');
    await _show(tester, const DormPickerPage(), card: card);
    for (final label in ['知行1号楼', '5', '532']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('重试'), findsOneWidget);
    card.powerError = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNothing);
    await tester.tap(find.text('设为我的宿舍'));
    await tester.pumpAndSettle();
    expect(card.binds, 1);
  });

  testWidgets('流水：前几个月是空的就自己往前取，取完六个月为止', (tester) async {
    final card = _FakeCard()..tradesOf = (_) => const [];
    await _show(tester, const TradesPage(), card: card);
    await tester.pumpAndSettle();
    expect(card.tradeMonths, hasLength(6));
    expect(find.text('近 6 个月没有流水'), findsOneWidget);
  });

  testWidgets('流水：翻到底接着取上一个月；取失败就停下，等人重试', (tester) async {
    final now = DateTime.now();
    final card = _FakeCard()
      ..tradesOf = (from) => [
            for (var i = 0; i < 40; i++)
              Trade(
                  merchant: '商户$i',
                  kind: '',
                  amount: -100,
                  at: DateTime(from.year, from.month, 1, 8, i),
                  terminal: ''),
          ];
    await _show(tester, const TradesPage(), card: card);
    await tester.pumpAndSettle();
    expect(card.tradeMonths, [now.month]);

    card.tradeError = TimeoutException('超时');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
    await tester.pumpAndSettle();
    expect(card.tradeMonths, hasLength(2));
    expect(find.text('重试'), findsOneWidget);

    card.tradeError = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(card.tradeMonths.length, greaterThan(2));
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('流水、账单、电费都能下拉刷新', (tester) async {
    for (final (page, calls) in [
      (const TradesPage(), (_FakeCard c) => c.tradeMonths.length),
      (const BillPage(), (_FakeCard c) => c.billCalls),
      (const ElectricityPage(), (_FakeCard c) => c.powerCalls),
    ]) {
      final card = _FakeCard(dorm: _myDorm());
      await _show(tester, page, card: card);
      await tester.pumpAndSettle();
      final before = calls(card);
      await tester.fling(find.byType(CustomScrollView), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(calls(card), greaterThan(before), reason: '$page');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('付款码：查结果偶尔失败不吭声，接着查；连着失败才说，查到了就收起', (tester) async {
    final card = _FakeCard()..statusError = TimeoutException('超时');
    await _show(tester, const PayCodePage(), card: card);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(card.statusCalls, 1);
    expect(find.text('暂未查到付款结果，正在重试'), findsNothing);
    // 下一次隔 6 秒，不是 3 秒。
    await tester.pump(const Duration(seconds: 3));
    expect(card.statusCalls, 1);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(card.statusCalls, 2);
    expect(find.text('暂未查到付款结果，正在重试'), findsOneWidget);

    card
      ..statusError = null
      ..nextStatus = const PayDone(title: '扫码支付', message: '支付成功', amount: 1250);
    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(seconds: 1));
    expect(card.statusCalls, 3);
    expect(find.text('暂未查到付款结果，正在重试'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('付款码：刷新途中按钮转圈，再点不多取', (tester) async {
    final card = _FakeCard();
    await _show(tester, const PayCodePage(), card: card);
    final hold = card.codeHold = Completer<void>();
    final before = card.codeCalls;
    await tester.tap(find.text('刷新'));
    await tester.pump();
    expect(tester.widget<RucButton>(find.byType(RucButton)).busy, isTrue);
    await tester.tap(find.byType(RucButton), warnIfMissed: false);
    await tester.pump();
    expect(card.codeCalls, before + 1);
    hold.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<RucButton>(find.byType(RucButton)).busy, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('付款码：连不上时隔几秒自己再取', (tester) async {
    final card = _FakeCard()
      ..codeError = DioException.connectionError(requestOptions: RequestOptions(), reason: '断网');
    await _show(tester, const PayCodePage(), card: card);
    expect(card.codeCalls, 1);
    card.codeError = null;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(card.codeCalls, 2);
    expect(find.text('重试'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
