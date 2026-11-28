import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/smartcard/exchange_log.dart';

void main() {
  late Directory dir;
  late ExchangeLog log;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('exchange_log');
    log = ExchangeLog(JsonCache(dir), keep: 2);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Exchange at(int minute, Object? response) => Exchange(
        at: DateTime(2026, 11, 28, 12, minute),
        path: '/scan/scanningConsume',
        request: {'openid': 'SECRET', 'qrcode': 'abc'},
        response: response,
      );

  test('落盘前抹掉 openid，别处照留', () async {
    await log.add(at(0, {'echo': 'SECRET', 'message': '支付成功'}),
        secrets: ['SECRET']);

    final saved = (await log.all()).single;
    expect(saved.request, {'openid': '<redacted>', 'qrcode': 'abc'});
    expect(saved.response, {'echo': '<redacted>', 'message': '支付成功'});
  });

  test('新的在前，超过上限丢最旧的', () async {
    for (var i = 0; i < 3; i++) {
      await log.add(at(i, {'n': i}));
    }

    expect((await log.all()).map((e) => e.response), [
      {'n': 2},
      {'n': 1},
    ]);
  });
}
