import 'dart:convert';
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

  group('落地地址', () {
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

    test('选定的宿舍存下来再读回来不变', () {
      final picked = MyDorm(
        building: parseBuildings(dorm['buildings']).first,
        room: parseRooms(dorm['rooms']).last,
      );
      final back = MyDorm.fromJson(asJsonObject(jsonEncode(picked.toJson())));

      expect(back.building.name, '知行1号楼');
      expect(back.building.group, '4');
      expect(back.room.id, '知行1号楼-532');
    });

    test('剩余电量', () {
      final electricity = Electricity.fromJson(dorm['electricity']);

      expect(electricity.kwh, 49);
      expect(electricity.pricePerKwh, 0.4883);
    });
  });
}
