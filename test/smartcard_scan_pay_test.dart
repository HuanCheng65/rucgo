import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/smartcard/datajson.dart';
import 'package:rucgo/systems/smartcard/exchange_log.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';

/// 落地到校园卡首页，之后的 POST 一律回 [answer]（按网页的 datajson 包好）。
class _Sessions implements SessionManager {
  _Sessions(this.answer);

  final Map<String, Object?> answer;
  final codec = Datajson();
  final sent = <Map<String, dynamic>>[];

  @override
  Future<Uri> land(RemoteSystem system, Uri entry, {List<String>? hops}) async =>
      Uri.parse('https://smartcard.ruc.edu.cn/#/pages/homepage/index/index?openid=${'a' * 64}&usertype=8');

  @override
  Future<Response<dynamic>> post(RemoteSystem system, Uri url, Object body) async {
    sent.add(Datajson.decode((body as Map)['datajson'] as String) as Map<String, dynamic>);
    return Response(
      requestOptions: RequestOptions(path: url.path),
      data: {'datajson': codec.encode(answer)},
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('测试没用到 ${invocation.memberName}');
}

void main() {
  group('超过单笔限额要输密码', () {
    ScanOutcome redirect(Map<String, Object?> data) => ScanOutcome.fromJson({
      'success': true,
      'resultData': {'url': '/pages/common/inputPass/inputPass', ...data},
    });

    test('认得出输密码页；交上去的码取跳转数据里的 qrcode，没有再取 data.qrcode', () {
      expect(redirect({'qrcode': 'A'}).needsPassword, isTrue);
      expect(redirect({'qrcode': 'A'}).passwordQrcode, 'A');
      expect(
        redirect({
          'data': {'qrcode': 'B'},
        }).passwordQrcode,
        'B',
      );
    });

    test('两处都没有 qrcode 就抛出，不拿扫到的原文顶', () {
      expect(() => redirect({}).passwordQrcode, throwsFormatException);
    });

    test('别的跳转页不算输密码', () {
      final other = ScanOutcome.fromJson({
        'success': true,
        'resultData': {'url': '/pages/pay/input'},
      });
      expect(other.needsPassword, isFalse);
    });

    test('scanningResult 的回包在外层', () {
      expect(PasswordPayOutcome.fromJson({'success': true, 'url': '/pages/x', 'message': ''}).success, isTrue);
      final declined = PasswordPayOutcome.fromJson({'success': false, 'message': '支付密码错误'});
      expect((declined.success, declined.message), (false, '支付密码错误'));
    });

    test('发出去的带着密码，收发记录里没有', () async {
      final dir = Directory.systemTemp.createTempSync('scan_pay');
      addTearDown(() => dir.deleteSync(recursive: true));
      final log = ExchangeLog(JsonCache(dir));
      final sessions = _Sessions({'success': true, 'message': '成功'});
      // 密码特意取时间戳里会出现的数字：按字段脱敏，不能把时间戳一起换坏。
      const password = '179586';
      final repo = SmartcardRepository(sessions, log, dir);

      final outcome = await repo.payWithPassword('CODE', password);

      expect(outcome.success, isTrue);
      expect(sessions.sent.single, containsPair('password', password));
      expect(sessions.sent.single, containsPair('qrcode', 'CODE'));
      final recorded = (await log.all()).single;
      expect((recorded.request as Map)['password'], '<redacted>');
      expect((recorded.request as Map)['paytime'], sessions.sent.single['paytime']);
      // 落盘的文件里也没有。
      for (final file in dir.listSync(recursive: true).whereType<File>()) {
        expect(file.readAsStringSync(), isNot(contains('"$password"')), reason: file.path);
      }
    });
  });

  test('付款回包与流水都带收银机号', () {
    final outcome = ScanOutcome.fromJson(
      asJsonObject(File('test/fixtures/smartcard_scan_paid.json').readAsStringSync()),
    );
    expect(outcome.terminal, '102036');
    final trades = parseTrades(asJsonObject(File('test/fixtures/smartcard_trades.json').readAsStringSync()));
    expect(trades.first.terminal, isNotEmpty);
  });
}
