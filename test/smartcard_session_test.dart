import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';

/// 校园卡会话过期后，接口把原生请求跳到 `/noPayTime`，那一页再跳回自己。
///
/// 形状取自 2026-12-03 00:01 真机报错：电费页报「noPayTime 的重定向超过 20 跳」。
void main() {
  const noPayTime = 'https://smartcard.ruc.edu.cn/noPayTime?openid=abc&message=x';

  _Server server() => _Server((url) => url.startsWith('https://smartcard.ruc.edu.cn/noPayTime')
      ? _redirect(url) // 跳回自己
      : _redirect(noPayTime));

  test('JSON POST 被跳到 noPayTime：不跟下去，报会话失效', () async {
    final s = server();
    final client = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: s);

    await expectLater(
      client.postJson(Uri.parse('https://smartcard.ruc.edu.cn/elepay/openElePay'), const {'datajson': 'x'}, smartcardSystem),
      throwsA(isA<SessionExpired>()),
    );
    expect(s.requested.where((u) => u.contains('noPayTime')), isEmpty);
  });

  test('GET 与表单 POST 被跳到 noPayTime：同样报会话失效', () async {
    final s = server();
    final client = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: s);

    await expectLater(
      client.fetch(Uri.parse('https://smartcard.ruc.edu.cn/channel/querySydl'), smartcardSystem),
      throwsA(isA<SessionExpired>()),
    );
    await expectLater(
      client.postForm(Uri.parse('https://smartcard.ruc.edu.cn/channel/x'), const {}, smartcardSystem),
      throwsA(isA<SessionExpired>()),
    );
    expect(s.requested.where((u) => u.contains('noPayTime')), isEmpty);
  });

  test('入口链途中被跳到 noPayTime：停在那里交出终点', () async {
    final client = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: server());
    final (terminal, _) = await client.trace(Uri.parse('https://smartcard.ruc.edu.cn/berserker-auth/cas/login'),
        stopAt: smartcardSystem.stopAt);
    expect(terminal.path, '/noPayTime');
  });

  test('只认校园卡自己的 noPayTime', () {
    expect(smartcardSystem.stopAt!(Uri.parse(noPayTime)), isTrue);
    expect(smartcardSystem.stopAt!(Uri.parse('https://smartcard.ruc.edu.cn/#/pages/home')), isFalse);
    expect(smartcardSystem.stopAt!(Uri.parse('https://example.com/noPayTime')), isFalse);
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
