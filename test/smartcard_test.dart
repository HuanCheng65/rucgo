import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/smartcard/datajson.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';

/// 2026-11-28 从 smartcard.ruc.edu.cn 取下的真实响应（已拆壳）。学工号、姓名、
/// openid、流水号一律换成了 X；付款码换成了同样长度、同样前缀的假串；用水码换成
/// 了编的六位数。
Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

void main() {
  group('datajson', () {
    // 定值由 openssl 独立算出，并在网页里用它自己的 CryptoJS 核对过逐字一致。
    const vector =
        'jihgfedcba6543217DrEYWD8Su0HRowEE+hfZimPAsyeWePaA6TAfnnx43Q=';

    test('与网页逐字一致', () {
      expect(
        Datajson().encode({'openid': 'x', 'orgid': '2'}, key: 'abcdefghij123456'),
        vector,
      );
    });

    test('拆壳能还原，用的是同一条密钥规则', () {
      expect(Datajson.decode(vector), {'openid': 'x', 'orgid': '2'});
    });

    test('随机密钥也拆得开', () {
      final codec = Datajson();
      final payload = {'beginDate': '2026-11-01', 'dateArray': ['2026-10', '2026-11']};

      expect(Datajson.decode(codec.encode(payload)), payload);
    });
  });

  group('金额', () {
    test('换算成分', () {
      expect(parseYuan('4.30'), 430);
      expect(parseYuan('-1.06'), -106);
      expect(parseYuan('10'), 1000);
      expect(parseYuan('0.5'), 50);
    });

    test('不认得的形状直接抛出', () {
      expect(() => parseYuan('4.30元'), throwsFormatException);
      expect(() => parseYuan(''), throwsFormatException);
    });
  });

  test('卡面上的姓名或类别缺了就抛，不印一张残的卡面', () {
    Map<String, dynamic> home() => asJsonObject(
        File('test/fixtures/smartcard_home.json').readAsStringSync())['data'];
    final account = CardAccount.fromJson(home());
    expect(account.kind, '硕士生');

    final missing = home();
    (missing['cardinfo'] as Map)['username'] = '';
    expect(() => CardAccount.fromJson(missing), throwsFormatException);
  });

  group('落地地址', () {
    test('被送到错误页不说原因，就不能当成「身份无权使用」', () {
      expect(
        () => SmartcardLanding.fromTerminal(
            Uri.parse('https://smartcard.ruc.edu.cn/?isError=ERROR#'),
            hops: [
              '302  https://smartcard.ruc.edu.cn/openV8HomePage?code=SECRET&state=miniapp',
              '200  https://smartcard.ruc.edu.cn/?isError=ERROR#',
            ]),
        throwsA(isA<SmartcardEntryFailed>()
            .having((e) => e.toString(), 'text', contains('/openV8HomePage'))
            .having((e) => e.toString(), 'text', isNot(contains('SECRET')))),
      );
    });

    test('身份在片段里', () {
      final landing = SmartcardLanding.fromTerminal(Uri.parse(
          'https://smartcard.ruc.edu.cn#/pages/homepage/index/index'
          '?openid=ABCDEF0123&usertype=8'));

      expect(landing.openid, 'ABCDEF0123');
      expect(landing.userType, '8');
    });

    test('片段里没有 openid 说明流程变了，不能当成没登录', () {
      expect(
        () => SmartcardLanding.fromTerminal(
            Uri.parse('https://smartcard.ruc.edu.cn/openV8HomePage?code=1')),
        throwsStateError,
      );
    });
  });

  test('success 为 false 时带着服务端的原因抛出', () {
    expect(
      () => openEnvelope({'success': false, 'message': '开放平台服务器通讯异常'}),
      throwsA(isA<SmartcardRefused>()
          .having((e) => e.message, 'message', '开放平台服务器通讯异常')),
    );
  });

  test('一卡通账户', () {
    final account = CardAccount.fromJson(_fixture('smartcard_home')['data']);

    expect(account.balance, 430);
    expect(account.statusLabel, '正常');
    expect(account.validUntil, DateTime(2029, 8, 10));
    expect(account.lastTradeAt, DateTime(2026, 11, 26, 22, 48, 19));
  });

  group('流水', () {
    test('按真实响应解析', () {
      final trades = parseTrades(_fixture('smartcard_trades'));

      expect(trades, hasLength(4));
      expect(trades.first.merchant, '知行1浴室');
      expect(trades.first.amount, -106);
      expect(trades.first.at, DateTime(2026, 11, 26, 22, 48, 19));
      expect(trades[2].merchant, '微信支付转账充值');
      expect(trades[2].amount, 1000);
    });

    test('区间里没有流水时服务端回 null', () {
      expect(parseTrades({'data': {'data': null}, 'success': true}), isEmpty);
    });
  });

  group('账单', () {
    final bill = _fixture('smartcard_bill');

    test('可查的月份', () {
      final months = BillMonths.fromJson(bill['open']);

      expect(months.months.first, '2026-06');
      expect(months.current, '2026-11');
    });

    test('分类名里拼着的金额去掉，金额取 value', () {
      final month = MonthlyBill.fromJson(bill['month']);

      expect(month.total, 6555);
      expect(month.items.map((i) => i.category),
          ['餐饮消费', '淋浴消费', '商超消费', '上网消费']);
      expect(month.items.first.amount, 5037);
    });

    test('分类合计等于总额', () {
      final month = MonthlyBill.fromJson(bill['month']);

      expect(month.items.fold<int>(0, (sum, i) => sum + i.amount), month.total);
    });

    test('近半年的金额本来就是分', () {
      final totals = parseHalfYear(bill['halfYear']);

      // 与同月账单的 sumamt 对得上。没有支出的月份不出现。
      expect(totals.last.month, '2026-11');
      expect(totals.last.amount, 6555);
      expect(totals, hasLength(3));
    });
  });

  group('用水码', () {
    final orders = _fixture('smartcard_water');

    test('当天申请过就给出那一条', () {
      final code = waterCodeOn(orders, DateTime(2026, 11, 26, 23));

      expect(code!.code, '482037');
      expect(code.used, isTrue);
    });

    test('当天没申请过就是 null，不拿前几天的码充数', () {
      expect(waterCodeOn(orders, DateTime(2026, 11, 27)), isNull);
    });
  });

  group('付款码', () {
    test('二维码里放的是解出来的字节', () {
      final code = PayCode.fromJson(_fixture('smartcard_paycode'));

      expect(code.text, hasLength(244));
      expect(code.payload, hasLength(122));
      expect(code.payload.take(3), [0x56, 0x38, 0x00]);
      expect(code.balance, 430);
    });

    test('不是 5638 开头的码不画', () {
      expect(
        () => PayCode.fromJson({
          'data': {'code': 'abcd', 'cardbal': '1.00'},
        }),
        throwsFormatException,
      );
    });
  });

  group('宿舍', () {
    final dorm = _fixture('smartcard_dorm');

    test('楼的分组号不是楼号', () {
      final buildings = parseBuildings(dorm['buildings']);
      final zhixing = buildings.where((b) => b.name.startsWith('知行'));

      expect(zhixing.map((b) => b.group).toSet(), {'4'});
    });

    test('楼层按层数排，不按字符串排', () {
      expect(parseFloors(dorm['floors']), ['1层', '2层', '5层', '9层', '10层', '11层']);
    });

    test('房间的短号', () {
      final rooms = parseRooms(dorm['rooms']);

      expect(rooms.last.id, '知行1号楼-532');
      expect(rooms.last.number, '532');
    });

    test('绑定关系读成宿舍，分组号就是 dbid', () {
      final bound = MyDorm.fromBinding(dorm['binding']);

      expect(bound.building.name, '知行1号楼');
      expect(bound.building.group, '4');
      expect(bound.floor, '5层');
      expect(bound.room.id, '知行1号楼-532');
    });

    test('已绑定时 checkBindRelation 回 success: false', () {
      expect(() => openEnvelope(dorm['checkBound']),
          throwsA(isA<SmartcardRefused>()
              .having((e) => e.message, 'message', 'CORE2024071901')));
      expect(openEnvelope(dorm['checkUnbound'])['success'], isTrue);
    });

    test('剩余电量', () {
      final electricity = Electricity.fromJson(dorm['electricity']);

      expect(electricity.kwh, 49);
      expect(electricity.pricePerKwh, 0.4883);
    });
  });

  group('付款码有没有被扫', () {
    final samples = _fixture('smartcard_paystatus');

    test('没人扫：success 为真、没有 url', () {
      expect(PayStatus.fromJson(samples['pending']), isA<PayPending>());
    });

    test('有 url 是扫过了，金额按分读', () {
      final done = PayStatus.fromJson({
        'success': true,
        'url': '/pages/common/success/success',
        'title': '扫码支付',
        'message': '支付成功',
        'data': {'txamt': '12.50'},
      });

      expect(done, isA<PayDone>().having((d) => d.amount, 'amount', 1250));
    });

    test('success 为假照网页当失败', () {
      expect(
        PayStatus.fromJson({'success': false, 'message': '余额不足'}),
        isA<PayFailed>().having((f) => f.message, 'message', '余额不足'),
      );
    });
  });

  group('扫一扫', () {
    test('按 type 分类，其余都算支付', () {
      ScanKind kind(Object? type) => ScanOutcome.fromJson({
            'success': true,
            'resultData': {'type': type},
          }).kind;

      expect(kind('scj'), ScanKind.checkIn);
      expect(kind('opendevice'), ScanKind.openValve);
      expect(kind('bindTray'), ScanKind.tray);
      expect(kind(null), ScanKind.payment);
    });

    test('有 url 就交给网页继续', () {
      final outcome = ScanOutcome.fromJson({
        'success': false,
        'message': '请输入金额',
        'resultData': {'url': '/pages/pay/input'},
      });

      expect(outcome.success, isFalse);
      expect(outcome.continueAt, '/pages/pay/input');
    });

    test('支付成功：读出金额与时刻', () {
      final outcome = ScanOutcome.fromJson(asJsonObject(
          File('test/fixtures/smartcard_scan_paid.json').readAsStringSync()));

      expect(outcome.success, isTrue);
      expect(outcome.kind, ScanKind.payment);
      expect(outcome.continueAt, isNull);
      expect(outcome.amount, 500);
      expect(outcome.paidAt, DateTime(2026, 11, 28, 19, 10, 5));
    });

    test('resultData 为空也读得出', () {
      final outcome = ScanOutcome.fromJson({'success': false, 'message': '无效码'});

      expect(outcome.kind, ScanKind.payment);
      expect(outcome.continueAt, isNull);
    });
  });

  group('缴费', () {
    test('电费金额照网页的算法，按分算', () {
      const power = Electricity(kwh: 49, pricePerKwh: 0.4883);
      expect(electricityCost(power, 1), 49);
      expect(electricityCost(power, 10), 488);
      expect(electricityCost(power, 500), 24415);
    });

    test('网费金额照人会输入的样子写', () {
      expect(yuanText(1000), '10');
      expect(yuanText(250), '2.50');
      expect(yuanText(5), '0.05');
    });

    test('订单号缺了就不往下扣款', () {
      final order = FeeOrder.fromJson({
        'success': true,
        'resultData': {'payorderno': 'P1', 'partnerjourno': 'J1'},
      });
      expect(order.number, 'P1');
      expect(order.partnerNumber, 'J1');
      expect(() => FeeOrder.fromJson({'success': true, 'resultData': {}}),
          throwsFormatException);
    });
  });

  test('银行卡号照网页校验：长度、数字、开头、校验位', () {
    expect(checkBankCardNumber('6212260000000000000'), isNull);
    expect(checkBankCardNumber('6212260000000000001'), BankCardProblem.checksum);
    expect(checkBankCardNumber('621226000000'), BankCardProblem.length);
    expect(checkBankCardNumber('62122600000000000a0'), BankCardProblem.digits);
    expect(checkBankCardNumber('1112260000000000000'), BankCardProblem.prefix);
  });

  test('学校回的卡号带掩码时只比末四位', () {
    expect(sameBankCard('6212260000000000000', '6212260000000000000'), isTrue);
    expect(sameBankCard('6212260000000000001', '6212260000000000000'), isFalse);
    expect(sameBankCard('621226******0000', '6212260000000000000'), isTrue);
    expect(sameBankCard('621226******1234', '6212260000000000000'), isFalse);
  });
}
