import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';

/// 同一站点的几个请求同时撞上登录链。
///
/// 链条的形状取自 2026-11-29 学务中心冷启动的实测（中间几跳省略）：接口跳自家
/// 登录页，再去 CAS 的 OAuth，回调签发会话后落在首页 `/campus`。
void main() {
  const list = 'https://xwzx.ruc.edu.cn/campus/v2/getlist';
  const stats = 'https://xwzx.ruc.edu.cn/campus/Score/stats';
  const login = 'https://xwzx.ruc.edu.cn/Login';
  const authorize = 'https://cas.ruc.edu.cn/cas/oauth2.0/authorize';
  const callback = 'https://xwzx.ruc.edu.cn/auth/oauth2.0/cas/callback';
  const home = 'https://xwzx.ruc.edu.cn/campus';

  test('冷启动时并发的请求只走一条登录链，各自都拿到数据', () async {
    final adapter = _Server((url, signedIn) => switch (url) {
          list => signedIn ? _json('{"code":0,"data":"list"}') : _redirect(login),
          stats => signedIn ? _json('{"code":0,"data":"stats"}') : _redirect(login),
          login => signedIn ? _redirect(home) : _redirect(authorize),
          authorize => _redirect(callback),
          callback => _redirect(home, cookies: ['sid=s1; Path=/']),
          home => _html('<!DOCTYPE html>'),
          _ => throw StateError('测试未准备该地址的响应：$url'),
        });
    final client = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: adapter);

    final both = await Future.wait([
      client.fetch(Uri.parse(list), studentAffairsSystem),
      client.postForm(Uri.parse(stats), const {}, studentAffairsSystem),
    ]);

    expect([for (final r in both) r.data['data']], ['list', 'stats']);
    expect(adapter.requested.where((u) => u == authorize), hasLength(1));
  });
}

/// 按地址与「请求有没有带会话」作答的假服务端。
class _Server implements HttpClientAdapter {
  _Server(this.reply);

  final ResponseBody Function(String url, bool signedIn) reply;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final url = options.uri.toString();
    requested.add(url);
    final cookie = options.headers['cookie'] as String? ?? '';
    return reply(url, cookie.contains('sid='));
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _redirect(String location, {List<String> cookies = const []}) =>
    ResponseBody.fromString('', 302, headers: {
      'location': [location],
      if (cookies.isNotEmpty) 'set-cookie': cookies,
    });

ResponseBody _html(String body) => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: ['text/html']
    });

ResponseBody _json(String body) => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType]
    });
