import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/web/open_web.dart';

void main() {
  // flutter_test 把 HttpClient 换成了只回 400 的假的；这里连本机的真服务器。
  setUp(() => HttpOverrides.global = null);

  Future<HttpServer> serve(void Function(HttpRequest request) handle, {SecurityContext? tls}) async {
    final server = tls == null
        ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
        : await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
    addTearDown(() => server.close(force: true));
    server.listen(handle);
    return server;
  }

  /// 所有域名都指向本机，并把本机当作公开地址。
  OpenWeb local({bool Function(InternetAddress)? public, SecurityContext? trust}) => OpenWeb(
    userAgent: () async => 'UA',
    lookup: (_) async => [InternetAddress.loopbackIPv4],
    public: public ?? (_) => true,
    trust: trust,
  );

  test('公开地址与内部地址', () {
    const inside = [
      '127.0.0.1', '10.1.2.3', '172.16.0.1', '172.31.9.9', '192.168.1.1', '169.254.169.254', '100.64.0.1', '0.0.0.0', //
      '224.0.0.1', '::1', '::', 'fe80::1', 'fd00::1', '::ffff:192.168.1.1', '64:ff9b::7f00:1',
    ];
    const outside = ['8.8.8.8', '172.32.0.1', '100.128.0.1', '198.18.0.5', '2606:4700::1', '::ffff:8.8.8.8'];
    for (final a in inside) {
      expect(isPublicAddress(InternetAddress(a)), isFalse, reason: a);
    }
    for (final a in outside) {
      expect(isPublicAddress(InternetAddress(a)), isTrue, reason: a);
    }
  });

  test('单看网址就不读的', () {
    for (final url in ['ftp://a.com', 'file:///etc/hosts', 'https://u:p@a.com', 'http://192.168.1.1/', 'https://my.ruc.edu.cn/', 'http://[::1]/']) {
      expect(OpenWeb.refusal(Uri.parse(url)), isNotNull, reason: url);
    }
    expect(OpenWeb.refusal(Uri.parse('https://arxiv.org/abs/1706.03762')), isNull);
  });

  test('跟着跳转走，不带也不留 Cookie', () async {
    final cookies = <int>[];
    final server = await serve((r) {
      cookies.add(r.cookies.length);
      if (r.uri.path == '/a') {
        r.response
          ..statusCode = 302
          ..headers.set('location', '/b')
          ..cookies.add(Cookie('s', '1'));
      } else {
        r.response
          ..headers.contentType = ContentType.html
          ..write('正文');
      }
      r.response.close();
    });
    final got = await local().fetch(Uri.parse('http://a.test:${server.port}/a'));
    expect((got.url.path, got.status, utf8.decode(got.bytes, allowMalformed: true).isNotEmpty), ('/b', 200, true));
    expect(cookies, [0, 0]);
  });

  test('域名指向内部地址的不连', () async {
    var asked = 0;
    final server = await serve((r) {
      asked++;
      r.response.close();
    });
    await expectLater(
      local(public: isPublicAddress).fetch(Uri.parse('http://a.test:${server.port}/')),
      throwsA(isA<WebPageRefused>()),
    );
    expect(asked, 0);
  });

  test('跳去学校网站或内部地址的停下', () async {
    for (final target in ['https://v.ruc.edu.cn/logout', 'http://192.168.1.1/']) {
      final server = await serve((r) => r.response
        ..statusCode = 302
        ..headers.set('location', target)
        ..close());
      await expectLater(local().fetch(Uri.parse('http://a.test:${server.port}/')), throwsA(isA<WebPageRefused>()));
    }
  });

  test('https 按域名核对证书', () async {
    const cert = 'test/web/tls/cert.pem';
    final server = await serve(
      (r) => (r.response..write('ok')).close(),
      tls: SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey('test/web/tls/key.pem'),
    );
    final web = local(trust: SecurityContext()..setTrustedCertificates(cert));
    expect(utf8.decode((await web.fetch(Uri.parse('https://example.test:${server.port}/'))).bytes), 'ok');
    await expectLater(web.fetch(Uri.parse('https://other.test:${server.port}/')), throwsA(isA<HandshakeException>()));
  });
}
