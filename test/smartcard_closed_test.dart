import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/smartcard/datajson.dart';
import 'package:rucgo/systems/smartcard/exchange_log.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';

/// 校园卡在缴费时段之外把请求跳到 `/noPayTime`，那一页再跳回自己。
///
/// 形状取自 2026-12-03 00:01 真机报错：电费页报「noPayTime 的重定向超过 20 跳」。
void main() {
  const message = '不在缴费期间，请稍后重试';
  final noPayTime = 'https://smartcard.ruc.edu.cn/noPayTime?openid=abc'
      '&message=${Uri.encodeQueryComponent(message)}';

  _Server closedServer() => _Server((url) => url.startsWith('https://smartcard.ruc.edu.cn/noPayTime')
      ? _redirect(url) // 跳回自己
      : _redirect(noPayTime));

  test('POST 被跳到 noPayTime：停下，报学校原话', () async {
    final server = closedServer();
    final client = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: server);

    final error = await client
        .postJson(Uri.parse('https://smartcard.ruc.edu.cn/elepay/openElePay'), const {'datajson': 'x'}, smartcardSystem)
        .then<Object?>((_) => null, onError: (Object e) => e);

    expect(error, isA<SystemClosed>().having((e) => e.message, 'message', message));
    expect(server.requested.where((u) => u.contains('noPayTime')), isEmpty);
    expect('$error', isNot(contains('openid')));
  });

  test('GET 与入口链途中被跳到 noPayTime：同样停下', () async {
    final client = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: closedServer());

    await expectLater(
      client.fetch(Uri.parse('https://smartcard.ruc.edu.cn/channel/querySydl'), smartcardSystem),
      throwsA(isA<SystemClosed>()),
    );
    await expectLater(
      client.trace(Uri.parse('https://smartcard.ruc.edu.cn/berserker-auth/cas/login'),
          closed: smartcardSystem.closedNotice),
      throwsA(isA<SystemClosed>()),
    );
  });

  group('取数被跳到 noPayTime', () {
    SmartcardRepository repo(_ClosedSessions sessions) {
      final dir = Directory.systemTemp.createTempSync('closed');
      addTearDown(() => dir.deleteSync(recursive: true));
      return SmartcardRepository(sessions, ExchangeLog(JsonCache(dir)), dir);
    }

    test('先当会话过期：重走入口链再发一次，通了就照常返回', () async {
      final sessions = _ClosedSessions(1);
      await repo(sessions).payCode();
      expect(sessions.landed, 2);
    });

    test('新会话仍被跳走：照学校原话抛出', () async {
      final sessions = _ClosedSessions(2);
      await expectLater(repo(sessions).payCode(),
          throwsA(isA<SystemClosed>().having((e) => e.message, 'message', '不在缴费期间，请稍后重试')));
      expect(sessions.landed, 2);
    });
  });

  test('只认校园卡自己的 noPayTime', () {
    expect(smartcardSystem.closedNotice!(Uri.parse(noPayTime)), message);
    expect(smartcardSystem.closedNotice!(Uri.parse('https://smartcard.ruc.edu.cn/noPayTime')), '');
    expect(smartcardSystem.closedNotice!(Uri.parse('https://smartcard.ruc.edu.cn/#/pages/home')), isNull);
    expect(smartcardSystem.closedNotice!(Uri.parse('https://example.com/noPayTime')), isNull);
  });
}

class _Server implements HttpClientAdapter {
  _Server(this.reply);

  final ResponseBody Function(String url) reply;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final url = options.uri.toString();
    requested.add(url);
    return reply(url);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _redirect(String location) =>
    ResponseBody.fromString('', 302, headers: {
      'location': [location],
    });

/// 前 [closedTimes] 次 POST 被跳到 noPayTime，之后正常回包。
class _ClosedSessions implements SessionManager {
  _ClosedSessions(this.closedTimes);

  int closedTimes;
  int landed = 0;
  final codec = Datajson();

  @override
  Future<Uri> land(RemoteSystem system, Uri entry, {List<String>? hops}) async {
    landed++;
    return Uri.parse('https://smartcard.ruc.edu.cn/#/pages/homepage/index/index?openid=${'a' * 64}&usertype=8');
  }

  @override
  Future<Response<dynamic>> post(RemoteSystem system, Uri url, Object body) async {
    if (closedTimes > 0) {
      closedTimes--;
      throw SystemClosed('不在缴费期间，请稍后重试', Uri.parse('https://smartcard.ruc.edu.cn/noPayTime'));
    }
    return Response(
      requestOptions: RequestOptions(path: url.path),
      data: {
        'datajson': codec.encode({
          'success': true,
          'data': {'code': '5638abcd', 'cardbal': '36.72'},
        }),
      },
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('测试没用到 ${invocation.memberName}');
}

