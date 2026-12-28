import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/auth.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/ui/card/card_page.dart';
import 'package:rucgo/ui/card/scan_flow.dart';
import 'package:rucgo/ui/card/trades_page.dart';
import 'package:rucgo/ui/card/scan_session.dart';

import 'support/auth.dart';
import 'support/settings.dart';

Map<String, dynamic> _fixture(String name) => asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

/// 能直接报码的假相机。
class _Reader implements CodeReader {
  void Function(BarcodeCapture)? _onDetect;

  void show(String text) => _onDetect!(
    BarcodeCapture(
      barcodes: [
        Barcode(
          rawValue: text,
          corners: const [Offset(120, 300), Offset(270, 300), Offset(270, 450), Offset(120, 450)],
          size: const Size(150, 150),
        ),
      ],
      size: const Size(390, 844),
    ),
  );

  @override
  Widget preview(void Function(BarcodeCapture) onDetect) {
    _onDetect = onDetect;
    return const ColoredBox(color: Color(0xFF333333));
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  DeviceOrientation get orientation => DeviceOrientation.portraitUp;

  @override
  void dispose() {}
}

/// 校园卡仓库：交码与输密码按 [answer]/[passwordAnswer] 回，并记下交了几次。
class _Card implements SmartcardRepository {
  _Card(this.answer, {this.passwordAnswer});

  final FutureOr<Map<String, dynamic>> Function() answer;
  final Map<String, dynamic>? passwordAnswer;
  final scanned = <String>[];
  final passwords = <(String, String)>[];

  @override
  Future<ScanOutcome> scan(String qrcode) async {
    scanned.add(qrcode);
    return ScanOutcome.fromJson(await answer());
  }

  @override
  Future<PasswordPayOutcome> payWithPassword(String qrcode, String password) async {
    passwords.add((qrcode, password));
    return PasswordPayOutcome.fromJson(passwordAnswer!);
  }

  @override
  Future<CardAccount> account() async => CardAccount.fromJson(_fixture('smartcard_home')['data']);

  @override
  Future<List<Trade>> trades({required DateTime from, required DateTime to, TradeKind kind = TradeKind.all}) async => [
    // 刚付的那一笔：与回包同一台收银机、同样金额、早一秒。
    Trade(merchant: '品园', kind: '虚拟卡主扫支付', amount: -500, at: DateTime(2026, 11, 28, 19, 10, 4), terminal: '102036'),
    ...parseTrades(_fixture('smartcard_trades')),
  ];

  @override
  Future<MyDorm?> myDorm() async => null;

  @override
  Future<File?> photo(String serial) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('样本里没有 ${invocation.memberName}');
}

Future<_Reader> _open(WidgetTester tester, _Card card) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final reader = _Reader();
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        smartcardRepositoryProvider.overrideWithValue(card),
        settingsProvider.overrideWith(() => MemorySettings()),
        authGateProvider.overrideWithValue(AuthGate(FakeAuth())),
        codeReaderProvider.overrideWithValue(() => reader),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const Scaffold(body: CardPage(active: true)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('扫一扫'));
  await tester.pumpAndSettle();
  expect(find.text('对准二维码'), findsOneWidget);
  return reader;
}

/// 交码之后：圆环在转，pumpAndSettle 等不完，按时间推几帧。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('付款：卡被拿起、写出金额与商户；之后再报的码一概不理；完成后卡落回去', (tester) async {
    final card = _Card(() => _fixture('smartcard_scan_paid'));
    final reader = await _open(tester, card);

    reader.show('.s:p010_A');
    reader.show('.s:p010_A');
    await _settle(tester);
    reader.show('.s:p010_B');
    await _settle(tester);

    expect(card.scanned, ['.s:p010_A']);
    expect(find.text('已付款'), findsOneWidget);
    expect(find.text('¥5.00'), findsOneWidget);
    expect(find.text('品园 · 19:10'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('已付款'), findsNothing);
    expect(find.text('¥4.30'), findsOneWidget);
  });

  testWidgets('回话没到之前一直是等待，不提前显示成功', (tester) async {
    final hold = Completer<Map<String, dynamic>>();
    final waiting = await _open(tester, _Card(() => hold.future));
    waiting.show('.s:p010_A');
    await _settle(tester);
    expect(find.text('已付款'), findsNothing);
    expect(find.text('¥5.00'), findsNothing);
    hold.complete({
      'success': true,
      'resultData': {'url': '/pages/common/inputPass/inputPass', 'qrcode': 'Q'},
    });
    await _settle(tester);
    expect(find.text('输入支付密码'), findsOneWidget);
  });

  testWidgets('输满密码：键盘从原处退场，圆环从看不见开始淡入', (tester) async {
    final card = _Card(
      () => {
        'success': true,
        'resultData': {'url': '/pages/common/inputPass/inputPass', 'qrcode': 'Q'},
      },
      passwordAnswer: {'success': true, 'message': ''},
    );
    final reader = await _open(tester, card);
    reader.show('.s:p010_A');
    await _settle(tester);
    for (final d in ['1', '2', '3', '4', '5', '6']) {
      await tester.tap(find.text(d));
    }
    await tester.pump();
    expect(find.text('输入支付密码'), findsOneWidget);
    final ring = tester.widget<Opacity>(
      find.ancestor(of: find.text('已付款'), matching: find.byType(Opacity)).first,
    );
    expect(ring.opacity, 0);
    await _settle(tester);
    expect(find.text('输入支付密码'), findsNothing);
    expect(find.text('已付款'), findsOneWidget);
  });

  testWidgets('学校说没成：写原因，可以重新扫', (tester) async {
    final card = _Card(() => {'success': false, 'message': '二维码已失效'});
    final reader = await _open(tester, card);

    reader.show('.s:p010_A');
    await _settle(tester);
    expect(find.text('未扣款'), findsOneWidget);
    expect(find.text('二维码已失效'), findsOneWidget);

    await tester.tap(find.text('重新扫描'));
    await tester.pumpAndSettle();
    expect(find.text('对准二维码'), findsOneWidget);
    reader.show('.s:p010_B');
    await _settle(tester);
    expect(card.scanned, ['.s:p010_A', '.s:p010_B']);
  });

  testWidgets('没收到回话：说不清扣没扣，不重发', (tester) async {
    final card = _Card(() => throw TimeoutException('超时'));
    final reader = await _open(tester, card);

    reader.show('.s:p010_A');
    await _settle(tester);
    expect(find.text('未收到结果'), findsOneWidget);
    expect(find.text('请先在流水中确认是否已扣款，再决定是否重新付款。'), findsOneWidget);
    expect(card.scanned, hasLength(1));

    // 就地给流水，不让人自己去找。
    await tester.tap(find.text('查看流水'));
    await tester.pumpAndSettle();
    expect(find.byType(TradesPage), findsOneWidget);
    expect(card.scanned, hasLength(1));
  });

  testWidgets('超过单笔限额：输 6 位密码，用跳转数据里的码交一次', (tester) async {
    final card = _Card(
      () => {
        'success': true,
        'resultData': {'url': '/pages/common/inputPass/inputPass', 'qrcode': 'Q'},
      },
      passwordAnswer: {'success': true, 'message': ''},
    );
    final reader = await _open(tester, card);

    reader.show('.s:p010_A');
    await _settle(tester);
    expect(find.text('输入支付密码'), findsOneWidget);
    for (final d in ['1', '2', '3', '4', '5', '6']) {
      await tester.tap(find.text(d));
      await tester.pump();
    }
    await _settle(tester);

    expect(card.passwords, [('Q', '123456')]);
    expect(find.text('已付款'), findsOneWidget);
    // 回话里没有金额，不编一个。
    expect(find.text('¥5.00'), findsNothing);
  });

  group('流程', () {
    test('跳转数据里没有码：什么都不发，照实说没成', () async {
      final calls = <String>[];
      final session = ScanSession(
        submit: (_) async => ScanOutcome.fromJson({
          'success': true,
          'resultData': {'url': '/pages/common/inputPass/inputPass'},
        }),
        payWithPassword: (q, p) async {
          calls.add(q);
          return const PasswordPayOutcome(success: true, message: '');
        },
      );
      session.detect('A');
      await session.send();
      expect(session.stage, ScanStage.password);
      await session.pay('123456');
      expect(session.stage, ScanStage.declined);
      expect(calls, isEmpty);
    });

    test('认出码之后放开，接着扫', () {
      final session = ScanSession(
        submit: (_) async => throw StateError('不该交'),
        payWithPassword: (_, _) async => throw StateError('不该交'),
      );
      expect(session.detect('A'), isTrue);
      expect(session.detect('B'), isFalse);
      session.release();
      expect(session.detect('B'), isTrue);
    });

    test('对流水：收银机、金额、时间都对上才算', () {
      final outcome = ScanOutcome.fromJson(_fixture('smartcard_scan_paid'));
      Trade trade({String terminal = '102036', int amount = -500, int minute = 10}) =>
          Trade(merchant: '品园', kind: '', amount: amount, at: DateTime(2026, 11, 28, 19, minute), terminal: terminal);
      expect(paidTrade(outcome, [trade()])?.merchant, '品园');
      expect(paidTrade(outcome, [trade(terminal: '999999')]), isNull);
      expect(paidTrade(outcome, [trade(amount: -400)]), isNull);
      expect(paidTrade(outcome, [trade(minute: 30)]), isNull);
    });
  });
}
