import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/request_signing.dart';

/// 摘要里除参数之外唯一的变量就是时间戳。钉住它，下面的定值才立得住。
const _timestamp = 1756704000000;

/// 与线上 easybook 同一套常量。它们是公开前端包里的应用级常量，与账号无关；
/// 用真的而不是编一组，是因为这些用例要守的正是「与服务端逐字一致」。
final _signer = ChingoSigner(
  base: Uri.parse('https://easybook.ruc.edu.cn/venue-server'),
  salt: 'c640ca392cd45fb3a55b00a63a86c618',
  appKey: '8fceb735082b5a529312040b58ea780b',
  clock: () => _timestamp,
);

Uri _api(String path) =>
    Uri.parse('https://easybook.ruc.edu.cn/venue-server$path');

void main() {
  group('摘要', () {
    // 三条定值按前端 `G` 函数的算法独立算出。整套方案 2026-09-01 对
    // /api/front/website/init 实测过：带签名回 code=200，不带回 code=400。
    test('GET：nocache 既进查询串也进摘要', () {
      final signed = _signer.get(_api('/api/front/website/init'));

      expect(signed.url.queryParameters['nocache'], '$_timestamp');
      expect(signed.headers['timestamp'], '$_timestamp');
      expect(signed.headers['sign'], '933e7781133c485a89584f4fed1c2754');
    });

    test('POST：空请求体照样有摘要', () {
      // 换令牌那一步就是这个形状：请求体是空对象，票据全在请求头里。
      final signed = _signer.post(_api('/api/login'), {});

      expect(signed.headers['app-key'], '8fceb735082b5a529312040b58ea780b');
      expect(signed.headers['sign'], 'd326073c455131c1b8c28caef2b23f6f');
    });

    test('各种取值混在一起', () {
      // 一次盖住四条规则：空串与嵌套对象跳过、false 不跳过、字符串先去空白、
      // 负数照原样。任何一条写反，摘要都对不上。
      final signed = _signer.post(_api('/api/venues'), {
        'page': -1,
        'size': -1,
        'name': '  羽毛球  ',
        'blank': '',
        'sub': {'a': 1},
        'flag': false,
      });

      expect(signed.headers['sign'], 'd263b3d9613349aab473c23fb9c33ff5');
    });

    test('请求头三件齐全', () {
      expect(_signer.post(_api('/api/login'), {}).headers.keys.toSet(),
          {'app-key', 'timestamp', 'sign'});
    });
  });

  group('参数的处理', () {
    test('0 与 false 不算空值', () {
      // 「假值一律跳过」是最容易写错的一处：前端跳的是对象、空串与 null，
      // 数字 0 与 false 照拼。漏掉它们，摘要就与服务端算的不一致。
      final withZero = _signer.post(_api('/api/venues'), {'count': 0});
      final without = _signer.post(_api('/api/venues'), {});

      expect(withZero.headers['sign'], isNot(without.headers['sign']));
    });

    test('空串与嵌套对象不进摘要，但仍在请求体里', () {
      final signed = _signer.post(_api('/api/venues'), {
        'blank': '',
        'sub': {'a': 1},
      });

      expect(signed.headers['sign'],
          _signer.post(_api('/api/venues'), {}).headers['sign']);
      expect(signed.body.keys, containsAll(['blank', 'sub']));
    });

    test('字符串值首尾的空白在发出去之前就去掉', () {
      expect(_signer.post(_api('/api/venues'), {'name': '  羽毛球  '}).body['name'],
          '羽毛球');
    });

    test('服务端自带的那几个键连同请求体一起删掉', () {
      // 前端删的是要发出去的那一份，不只是摘要的输入。留着它们，发出去的参数
      // 与签名的输入就成了两回事。
      final signed = _signer.post(_api('/api/venues'), {
        'id': 7,
        'gmtCreate': '2026-09-01',
        'creator': 'x',
        'name': '羽毛球',
      });

      expect(signed.body.keys, ['name']);
    });

    test('浮点数当场拒绝，不让它变成一句「请求参数错误」', () {
      // JavaScript 把 1.0 写成 1，Dart 写成 1.0，摘要因此不同；而对不上的表现
      // 是服务端回 code=400，读不出是这里的事。
      expect(() => _signer.post(_api('/api/venues'), {'price': 1.0}),
          throwsA(isA<ArgumentError>()));
    });
  });

  group('path', () {
    test('签的是去掉基址之后那一段', () {
      // 摘要里的 path 是 /api/right，不是 /venue-server/api/right。整条路径都
      // 拿去签，服务端一律回「请求参数错误」。
      final rootBased = ChingoSigner(
        base: Uri.parse('https://easybook.ruc.edu.cn'),
        salt: _signer.salt,
        appKey: _signer.appKey,
        clock: () => _timestamp,
      );

      expect(
        _signer.post(_api('/api/right'), {}).headers['sign'],
        isNot(rootBased
            .post(Uri.parse('https://easybook.ruc.edu.cn/venue-server/api/right'),
                {})
            .headers['sign']),
      );
    });

    test('地址不在基址之下就抛出', () {
      expect(
        () =>
            _signer.post(Uri.parse('https://easybook.ruc.edu.cn/api/right'), {}),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => _signer.post(
            Uri.parse('https://jyc.ruc.edu.cn/venue-server/api/right'), {}),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
