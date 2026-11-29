import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/visitor.dart';
import 'package:rucgo/systems/visitor/visitor.dart';
import 'package:rucgo/systems/visitor/visitor_crypto.dart';
import 'package:rucgo/systems/visitor/visitor_repository.dart';
import 'package:rucgo/ui/visitor/visitor_form_page.dart';

/// 测试用的一对 RSA 钥匙，公钥写成服务端给的样子（base64 的 SubjectPublicKeyInfo）。
final _keys = () {
  final random = FortunaRandom()..seed(KeyParameter(Uint8List.fromList(List.generate(32, (i) => i))));
  final generator = RSAKeyGenerator()
    ..init(ParametersWithRandom(RSAKeyGeneratorParameters(BigInt.from(65537), 1024, 64), random));
  final pair = generator.generateKeyPair();
  final public = pair.publicKey as RSAPublicKey;
  final spki = ASN1Sequence(elements: [
    ASN1Sequence(elements: [ASN1ObjectIdentifier.fromName('rsaEncryption'), ASN1Null()]),
    ASN1BitString(stringValues: ASN1Sequence(elements: [
      ASN1Integer(public.modulus),
      ASN1Integer(public.exponent),
    ]).encode()),
  ]);
  return (base64Encode(spki.encode()), pair.privateKey as RSAPrivateKey);
}();

String _rsaDecrypt(String b64) {
  final engine = PKCS1Encoding(RSAEngine())..init(false, PrivateKeyParameter<RSAPrivateKey>(_keys.$2));
  return utf8.decode(engine.process(base64Decode(b64)));
}

/// 按地址回放预设响应，记下每个请求与请求体。
class _Adapter implements HttpClientAdapter {
  _Adapter(this.script);

  final Map<String, String> script;
  final requests = <(String, Object?)>[];
  final contentTypes = <String, String?>{};

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final url = options.uri.toString();
    Object? sent;
    if (body != null) {
      final bytes = await body.expand((b) => b).toList();
      sent = jsonDecode(utf8.decode(bytes));
    }
    requests.add((url, sent));
    contentTypes[url] = options.contentType;
    final key = script.keys.where((k) => url.startsWith(k)).firstOrNull;
    if (key == null) throw StateError('测试脚本没有准备 $url');
    return ResponseBody.fromString(script[key]!, 200, headers: {
      Headers.contentTypeHeader: ['application/json;charset=UTF-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}

/// 第一次请求某个地址时回一张网页（换票后落在门户首页的样子），之后照常。
class _HtmlFirst implements HttpClientAdapter {
  _HtmlFirst(this.inner, this.url, this.first);

  final _Adapter inner;
  final String url;
  final bool Function() first;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    if (options.uri.toString() == url && first()) {
      return ResponseBody.fromString('<!doctype html><html lang="zh_CN"></html>', 200, headers: {
        Headers.contentTypeHeader: ['text/html;charset=UTF-8'],
      });
    }
    return inner.fetch(options, body, cancel);
  }

  @override
  void close({bool force = false}) {}
}

class _Store implements SessionStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

const _base = 'https://guest.ruc.edu.cn/visitor';

Map<String, String> _script({String addBatch = '{"code":"0","msg":"ok","data":null}'}) => {
      '$_base/ui/v1/parkService/list': '{"code":"0","data":[]}',
      '$_base/ui/v1/commonService/getPublicKey': jsonEncode({'code': '0', 'data': {'publicKey': _keys.$1}}),
      '$_base/ui/v1/orderService/order/addBatch': addBatch,
      '$_base/ui/v1/orderService/order/cancel': '{"code":"0","msg":"ok","data":null}',
      '$_base/static/i18n/zh_CN/translate.json':
          '{"visitor":{"reserve":{"addFail":"{name} 当天已有预约"}}}',
    };

VisitorRepository _repo(_Adapter adapter) => VisitorRepository(SessionManager(
      store: _Store(),
      http: RucHttp(jar: CookieJar(), userAgent: 'test', adapter: adapter),
    ));

const _campus = VisitorCampus(id: 'zgc', name: '中关村校区');

VisitorRequest _request({String purpose = '参访游玩', String detail = ''}) => VisitorRequest(
      campus: _campus,
      days: [DateTime(2026, 12, 1), DateTime(2026, 12, 2)],
      gates: const [VisitorGate(id: 'g1', name: '中关村校门'), VisitorGate(id: 'g2', name: '中关村校门（含北园）')],
      visitors: const [
        VisitorEntry(
          name: '王思远',
          phone: '13811112071',
          identityType: IdentityType.idCard,
          identityNumber: '11010119900101123X',
          plate: '京A12345',
          plateColor: PlateColor.green,
        ),
      ],
      purpose: purpose,
      purposeDetail: detail,
    );

void main() {
  test('字段加密：AES-CBC 的十六进制能解回原文；钥匙用公钥加密后只有私钥解得开', () {
    final cipher = VisitorCipher(_keys.$1, random: Random(1));
    expect(cipher.key, matches(RegExp(r'^[a-z0-9]{16}$')));
    final hex = cipher.encrypt('13811112071');
    expect(hex, matches(RegExp(r'^[0-9a-f]+$')));
    expect(hex.length, 32);
    expect(cipher.decrypt(hex), '13811112071');
    expect(_rsaDecrypt(cipher.encryptedKey), cipher.key);
    expect(_rsaDecrypt(cipher.encryptedIv), cipher.iv);
  });

  test('提交：每天一段 00:00–23:55，校门逗号分隔，手机号与证件号加了密', () async {
    final adapter = _Adapter(_script());
    await _repo(adapter).submit(_request());

    final body = adapter.requests.firstWhere((r) => r.$1.endsWith('addBatch')).$2! as Map;
    expect(body['parkId'], 'zgc');
    expect(body['purpose'], '参访游玩');
    expect(body['privilegeGroupIds'], 'g1,g2');
    expect(body['leader'], '');
    expect(body['timeBatch'], [
      '2026-12-01T00:00:00.000+08:00,2026-12-01T23:55:00.000+08:00',
      '2026-12-02T00:00:00.000+08:00,2026-12-02T23:55:00.000+08:00',
    ]);
    final visitor = (body['visitorSimpleInfosBatch'] as List).single as Map;
    expect(visitor['name'], '王思远');
    expect(visitor['identityId'], 111);
    expect(visitor['plateColor'], 4);
    expect(visitor['carNumber'], '京A12345');

    // 服务端用同一把钥匙解：从 aesKey、aesIv 解出钥匙，再解两个字段。
    final key = _rsaDecrypt(body['aesKey'] as String);
    final iv = _rsaDecrypt(body['aesIv'] as String);
    final aes = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(false, PaddedBlockCipherParameters(
        ParametersWithIV(KeyParameter(Uint8List.fromList(utf8.encode(key))), Uint8List.fromList(utf8.encode(iv))),
        null,
      ));
    String open(String hex) => utf8.decode(aes.process(Uint8List.fromList([
          for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
        ])));
    expect(open(visitor['phoneNum'] as String), '13811112071');
  });

  test('取消：按批次号取消，请求体是 JSON 的字符串数组', () async {
    final adapter = _Adapter(_script());
    await _repo(adapter).cancel(VisitorBooking(
      orderId: 'o1',
      visitBatch: 'b1',
      name: '王思远',
      phone: '',
      purpose: '参访游玩',
      start: DateTime(2026, 12, 1),
      end: DateTime(2026, 12, 1, 23, 55),
      status: VisitorStatus.valid,
      campus: '',
      gates: '',
    ));
    final url = '$_base/ui/v1/orderService/order/cancel';
    expect(adapter.requests.firstWhere((r) => r.$1 == url).$2, ['b1']);
    expect(adapter.contentTypes[url], startsWith('application/json'));
  });

  test('选了「其他」：事由写成「其他;写明的内容」', () async {
    final adapter = _Adapter(_script());
    await _repo(adapter).submit(_request(purpose: otherPurpose, detail: '取回遗失物品'));
    final body = adapter.requests.firstWhere((r) => r.$1.endsWith('addBatch')).$2! as Map;
    expect(body['purpose'], '其他;取回遗失物品');
  });

  test('只约上一部分：照样当失败报出来，写明哪几条没约上', () async {
    final adapter = _Adapter(_script(
      addBatch: '{"code":"0","msg":"visitor.reserve.addFail","data":[{"name":"王思远"}]}',
    ));
    await expectLater(
      _repo(adapter).submit(_request()),
      throwsA(isA<VisitorFailure>().having((e) => e.message, 'message', '王思远 当天已有预约')),
    );
  });

  test('服务端拒绝：本地化键换成译文；查不到就原样给键', () async {
    final adapter = _Adapter(_script(addBatch: '{"code":"0x1234","msg":"visitor.reserve.unknown"}'));
    await expectLater(
      _repo(adapter).submit(_request()),
      throwsA(isA<VisitorFailure>().having((e) => e.message, 'message', 'visitor.reserve.unknown')),
    );
  });

  test('校区没配可约天数：照网页按 7 天；配了就照配的', () {
    final rules = CampusRules.fromJson([
      {'paramName': 'needApproval', 'content': '0'},
    ], const []);
    expect(rules.days, 7);
    expect(rules.needsApprover, isFalse);
    expect(
      CampusRules.fromJson([
        {'paramName': 'needApproval', 'content': '1'},
        {'paramName': 'innerOrderDay', 'content': '3'},
      ], const []).days,
      3,
    );
  });

  test('头一次换票落在门户首页：重放一次再取，拿到的是数据', () async {
    var parks = 0;
    final adapter = _Adapter({});
    adapter.script['$_base/ui/v1/parkService/list'] = '{"code":"0","data":[{"parkId":"zgc","parkName":"中关村校区"}]}';
    final html = _HtmlFirst(adapter, '$_base/ui/v1/parkService/list', () => parks++ == 0);
    final repo = VisitorRepository(SessionManager(
      store: _Store(),
      http: RucHttp(jar: CookieJar(), userAgent: 'test', adapter: html),
    ));
    final campuses = await repo.campuses();
    expect(campuses.single.name, '中关村校区');
    expect(parks, greaterThan(1));
  });

  test('预约记录：时刻取 UTC 毫秒；没见过的状态码报错', () {
    Map<String, dynamic> row(int status) => {
          'orderId': 'o1',
          'visitBatch': 'b1',
          'name': '王思远',
          'phoneNum': '138****2071',
          'purpose': '参访游玩',
          'startTimeUTC': DateTime(2026, 12, 1).millisecondsSinceEpoch,
          'endTimeUTC': DateTime(2026, 12, 1, 23, 55).millisecondsSinceEpoch,
          'status': status,
          'parkName': '中关村校区',
          'privilegeGroupNames': null,
        };
    final b = VisitorBooking.fromJson(row(1));
    expect(b.start, DateTime(2026, 12, 1));
    expect(b.status, VisitorStatus.valid);
    expect(b.status.upcoming, isTrue);
    expect(b.gates, '');
    expect(VisitorBooking.fromJson(row(6)).status.upcoming, isFalse);
    expect(() => VisitorBooking.fromJson(row(42)), throwsFormatException);
  });

  testWidgets('再约一次：照记录填好校区、事由；手机号与证件号从常用访客里按姓名找回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final booking = VisitorBooking(
      orderId: 'o1',
      visitBatch: 'b1',
      name: '王思远',
      phone: '138****2071',
      purpose: '会议培训',
      start: DateTime(2026, 11, 20),
      end: DateTime(2026, 11, 20, 23, 55),
      status: VisitorStatus.signedOut,
      campus: '通州校区',
      gates: '',
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        visitorCampusesProvider.overrideWith((ref) async => const [_campus, VisitorCampus(id: 'tz', name: '通州校区')]),
        campusRulesProvider.overrideWith((ref, _) async =>
            const CampusRules(gates: [VisitorGate(id: 'g1', name: '通州所有校门')], needsApprover: false, days: 7, notice: '')),
        visitorPurposesProvider.overrideWith((ref) async => const ['参访游玩', '会议培训']),
        pastVisitorsProvider.overrideWith((ref) async => const [
              PastVisitor(name: '王思远', phone: '13811112071', identityNumber: '11010119900101123X', identityType: IdentityType.idCard),
            ]),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: VisitorFormPage(again: booking),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('通州所有校门'), findsOneWidget);
    expect(find.widgetWithText(TextField, '13811112071'), findsOneWidget);
    expect(find.widgetWithText(TextField, '11010119900101123X'), findsOneWidget);
  });

  testWidgets('表单：没选日期就提交，就地说明；不发请求', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        visitorCampusesProvider.overrideWith((ref) async => const [_campus]),
        campusRulesProvider.overrideWith((ref, _) async => const CampusRules(
              gates: [VisitorGate(id: 'g1', name: '中关村校门')],
              needsApprover: false,
              days: 7,
              notice: '每人每天每次只能选择一个校区。',
            )),
        visitorPurposesProvider.overrideWith((ref) async => const ['参访游玩', '会议培训']),
        pastVisitorsProvider.overrideWith((ref) async => const [
              PastVisitor(name: '王思远', phone: '13811112071', identityNumber: '11010119900101123X', identityType: null),
            ]),
        visitorRepositoryProvider.overrideWith((ref) => throw StateError('不该提交')),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const VisitorFormPage(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('中关村校门'), findsOneWidget);
    expect(find.text('其他（需写明）'), findsOneWidget);

    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(find.text('请选择来访日期'), findsOneWidget);

    // 常用访客一点填好姓名；回包没写证件类型，要人自己选。
    await tester.tap(find.text('今天'));
    await tester.tap(find.text('中关村校门'));
    await tester.tap(find.widgetWithText(InkWell, '王思远').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(find.text('请选择第 1 位访客的证件类型'), findsOneWidget);
  });
}
