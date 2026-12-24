import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/net.dart';
import 'package:rucgo/capabilities/permissions.dart';

/// 假服务端：按「方法 地址」作答，记下每个请求带的 Cookie 头与请求体。
class _Server implements HttpClientAdapter {
  _Server(this.reply);

  final ResponseBody Function(RequestOptions options, String cookie, Uint8List body) reply;
  final requests = <({String method, String url, String cookie, Map<String, dynamic> headers, String body})>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final body = BytesBuilder();
    if (requestStream != null) await requestStream.forEach(body.add);
    final bytes = body.takeBytes();
    final cookie = options.headers['cookie'] as String? ?? '';
    requests.add((
      method: options.method,
      url: options.uri.toString(),
      cookie: cookie,
      headers: options.headers,
      body: utf8.decode(bytes, allowMalformed: true),
    ));
    return reply(options, cookie, bytes);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _redirect(String to, {int status = 302, List<String> cookies = const []}) =>
    ResponseBody.fromString('', status, headers: {
      'location': [to],
      if (cookies.isNotEmpty) 'set-cookie': cookies,
    });

ResponseBody _ok(String body, {List<String> cookies = const [], String type = 'text/html; charset=utf-8'}) =>
    ResponseBody.fromString(body, 200, headers: {
      'content-type': [type],
      if (cookies.isNotEmpty) 'set-cookie': cookies,
    });

class _Caller implements CapabilityCaller {
  _Caller(this.id, this.scopes);

  @override
  final String id;

  @override
  String get name => id;

  @override
  final Set<String> scopes;

  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

/// 迷你应用：每个学校系统要用户允许，[refused] 里的不允许。
class _App extends _Caller implements PermissionHolder {
  _App(super.id, super.scopes, {this.refused = const {}});

  final Set<String> refused;

  /// 核对过哪些主机。
  final asked = <String?>[];

  @override
  Future<bool> permit(PermissionNeed need) async {
    asked.add(need.target);
    if (refused.contains(need.target)) throw CapabilityError(CapabilityError.notPermitted, '未允许', need.key);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late CookieJar shared;
  late Map<String, CookieJar> appJars;

  NetFetcher fetcher(_Server server, {NetPace pace = const NetPace()}) => NetFetcher(
        pace: pace,
        root: () async => Directory.systemTemp,
        school: () async => (jar: shared, userAgent: 'RUCGo-test'),
        userAgent: () async => 'RUCGo-test',
        adapter: server,
        appJar: (caller) async => appJars.putIfAbsent(caller, CookieJar.new),
      );

  setUp(() {
    shared = CookieJar();
    appJars = {};
  });

  Future<Object> error(Future<Object?> f) async {
    try {
      await f;
    } catch (e) {
      return e;
    }
    fail('没有抛错');
  }

  test('没声明的域名、登录用的地址都不能访问', () async {
    final net = fetcher(_Server((_, _, _) => _ok('hi')));
    final app = _Caller('app:a', {'net:api.example.com'});
    expect(await error(net.fetch(app, {'url': 'https://other.example.com/'})),
        isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied));
    expect(await error(net.fetch(_Caller('app:a', {'school:jw.ruc.edu.cn'}), {'url': 'https://cas.ruc.edu.cn/cas/login'})),
        isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied));
    expect(await error(net.fetch(app, {'url': 'ftp://api.example.com/'})),
        isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.invalid));
  });

  test('付款、改密码、绑银行卡的地址不发出去，跳转过去的也不行；校园卡别的地址照常', () async {
    final server = _Server((o, _, _) => o.uri.path == '/go' ? _redirect('/netpay/consumeFromYktToNet', status: 307) : _ok('ok'));
    final net = fetcher(server);
    for (final scope in ['school:smartcard.ruc.edu.cn', 'net:smartcard.ruc.edu.cn']) {
      final app = _Caller('app:$scope', {scope});
      for (final (method, path) in [
        ('POST', '/elepay/consumeFromYktToEle'),
        ('GET', '/virtualcard/qrcodePwdModify?x=1'),
        ('POST', '//bankcard/ADDBANKCARD;a=1/'),
        ('POST', '/scan/scanning%43onsume'),
        ('POST', '/go'),
      ]) {
        expect(await error(net.fetch(app, {'url': 'https://smartcard.ruc.edu.cn$path', 'method': method})),
            isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied), reason: path);
      }
      await net.fetch(app, {'url': 'https://smartcard.ruc.edu.cn/bill/openMyBill', 'method': 'POST'});
    }
    expect({for (final r in server.requests) Uri.parse(r.url).path}, {'/go', '/bill/openMyBill'});
  });

  test('访问学校网站限速：攒着的用完就排队，排得太久的不收；别的网站、别的应用不受影响', () async {
    final server = _Server((_, _, _) => _ok('ok'));
    final net = fetcher(
      server,
      pace: const NetPace(burst: 3, every: Duration(milliseconds: 100), patience: Duration(milliseconds: 150)),
    );
    final app = _Caller('app:a', {'school:jw.ruc.edu.cn', 'net:api.example.com'});
    Future<Object?> school(_Caller who) => net.fetch(who, {'url': 'https://jw.ruc.edu.cn/x'});

    final watch = Stopwatch()..start();
    final asked = [for (var i = 0; i < 6; i++) school(app).then<Object?>((_) => null, onError: (Object e) => e)];
    await school(_Caller('app:b', {'school:jw.ruc.edu.cn'}));
    await net.fetch(app, {'url': 'https://api.example.com/'});
    expect(watch.elapsedMilliseconds, lessThan(90));

    final results = await Future.wait(asked);
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(95));
    expect(results.take(4), everyElement(isNull));
    expect(results.skip(4), everyElement(isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.limited)));
  });

  test('通配只配子域名', () {
    final d = NetDeclarations.of({'net:*.example.com', 'school:jw.ruc.edu.cn'});
    expect(d.allows('a.example.com'), isTrue);
    expect(d.allows('a.b.example.com'), isTrue);
    expect(d.allows('example.com'), isFalse);
    expect(d.allows('badexample.com'), isFalse);
    expect(d.allows('JW.ruc.edu.cn'), isTrue);
    expect(d.school('jw.ruc.edu.cn'), isTrue);
    expect(NetDeclarations.problem('net:https://a.com'), isNotNull);
    expect(NetDeclarations.problem('net:*.example.com'), isNull);
    expect(NetDeclarations.problem('school:*.ruc.edu.cn'), isNotNull);
    expect(NetDeclarations.problem('school:example.com'), isNotNull);
    expect(NetDeclarations.problem('school:cas.ruc.edu.cn'), isNotNull);
    expect(NetDeclarations.problem('net:*.ruc.edu.cn'), isNotNull);
  });

  test('匿名访问：应用自己的 Cookie 罐，看不到 Set-Cookie，设不了 Cookie 与 UA', () async {
    final server = _Server((o, cookie, _) => switch (o.uri.path) {
          '/login' => _ok('{"ok":1}', cookies: ['sid=abc; Path=/'], type: 'application/json'),
          _ => _ok(cookie.contains('sid=abc') ? 'in' : 'out'),
        });
    final net = fetcher(server);
    final app = _Caller('app:a', {'net:api.example.com'});

    final login = await net.fetch(app, {
      'url': 'https://api.example.com/login',
      'headers': [
        ['Cookie', 'forged=1'],
        ['User-Agent', 'evil'],
        ['X-Token', 't'],
      ],
    });
    expect(login['status'], 200);
    expect(login['text'], '{"ok":1}');
    expect([for (final h in login['headers']! as List) (h as List).first], isNot(contains('set-cookie')));
    final first = server.requests.single;
    expect(first.cookie, isNot(contains('forged')));
    expect(first.headers['user-agent'], 'RUCGo-test');
    expect(first.headers['x-token'], 't');

    expect((await net.fetch(app, {'url': 'https://api.example.com/me'}))['text'], 'in');
    // 别的应用用的是另一个罐子。
    expect((await net.fetch(_Caller('app:b', {'net:api.example.com'}), {'url': 'https://api.example.com/me'}))['text'], 'out');
    // App 自己的罐子没沾上。
    expect(await shared.loadForRequest(Uri.parse('https://api.example.com/')), isEmpty);
  });

  test('不是 UTF-8 的响应交原始字节', () async {
    final gbk = Uint8List.fromList([0xc4, 0xe3, 0xba, 0xc3]);
    final net = fetcher(_Server((_, _, _) => ResponseBody.fromBytes(gbk, 200, headers: {
          'content-type': ['text/html; charset=gbk'],
        })));
    final r = await net.fetch(_Caller('app:a', {'net:old.example.com'}), {'url': 'http://old.example.com/'});
    expect(r['text'], isNull);
    expect(base64Decode(r['base64']! as String), gbk);
  });

  test('跳转到学校系统也要用户允许：不允许的不发请求，允许的只核对一次', () async {
    final server = _Server((o, _, _) => switch (o.uri.toString()) {
      'https://me.example.com/go' => _redirect('https://jw.ruc.edu.cn/grades'),
      'https://me.example.com/cas' => _redirect('https://jw.ruc.edu.cn/cas'),
      'https://jw.ruc.edu.cn/cas' => _redirect('https://jw.ruc.edu.cn/grades'),
      'https://card.ruc.edu.cn/a' => _redirect('https://card.ruc.edu.cn/b'),
      'https://card.ruc.edu.cn/b' => _redirect('https://jw.ruc.edu.cn/grades'),
      _ => _ok('成绩'),
    });
    final net = fetcher(server);
    const scopes = {'net:me.example.com', 'school:jw.ruc.edu.cn', 'school:card.ruc.edu.cn'};

    // 从自己的服务器、从允许过的另一个系统跳过去，都一样。
    for (final (from, sent) in [('https://me.example.com/go', 1), ('https://card.ruc.edu.cn/a', 2)]) {
      server.requests.clear();
      final app = _App('app:$from', scopes, refused: {'jw.ruc.edu.cn'});
      expect(await error(net.fetch(app, {'url': from})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.notPermitted));
      expect(app.asked, ['jw.ruc.edu.cn'], reason: '起点由注册表核对过，不再问');
      expect(server.requests, hasLength(sent));
      expect(server.requests.where((r) => r.url.contains('jw.ruc.edu.cn')), isEmpty);
    }

    final app = _App('app:ok', scopes);
    final r = await net.fetch(app, {'url': 'https://me.example.com/cas'});
    expect(r['status'], 200);
    expect(app.asked, ['jw.ruc.edu.cn']);
  });

  test('跟随跳转：POST 遇 302 改 GET；manual 交回真的 3xx；跳到没声明的域名报错', () async {
    final server = _Server((o, _, _) => switch (o.uri.toString()) {
          'https://a.example.com/submit' => _redirect('/done'),
          'https://a.example.com/done' => _ok('done'),
          'https://a.example.com/away' => _redirect('https://evil.example.org/x'),
          _ => throw StateError(o.uri.toString()),
        });
    final net = fetcher(server);
    final app = _Caller('app:a', {'net:a.example.com'});
    final body = base64Encode(utf8.encode('x=1'));

    final r = await net.fetch(app, {
      'url': 'https://a.example.com/submit',
      'method': 'POST',
      'body': body,
      'headers': [
        ['content-type', 'application/x-www-form-urlencoded'],
      ],
    });
    expect(r['text'], 'done');
    expect(r['redirected'], isTrue);
    expect(r['url'], 'https://a.example.com/done');
    expect(server.requests.last.method, 'GET');
    expect(server.requests.last.body, '');

    final manual = await net.fetch(app, {'url': 'https://a.example.com/submit', 'method': 'POST', 'body': body, 'redirect': 'manual'});
    expect(manual['status'], 302);
    expect([for (final h in manual['headers']! as List) if ((h as List).first == 'location') h.last], ['/done']);

    expect(await error(net.fetch(app, {'url': 'https://a.example.com/away'})),
        isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied));
  });

  group('以身份访问学校系统', () {
    const page = 'https://jw.ruc.edu.cn/page';
    const sso = 'https://jw.ruc.edu.cn/sso';
    const cas = 'https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2Fjw.ruc.edu.cn%2Fsso';

    ResponseBody jw(RequestOptions o, String cookie, {String loginPage = ''}) {
      final url = o.uri.toString();
      if (url.startsWith('https://cas.ruc.edu.cn/cas/login')) {
        return cookie.contains('CASTGC=') ? _redirect('$sso?ticket=ST-1') : _ok(loginPage);
      }
      if (url.startsWith(sso)) return _redirect(page, cookies: ['JSESSIONID=app1; Path=/']);
      if (url == page) {
        return cookie.contains('JSESSIONID=app1') ? _ok('${o.method} 成绩') : _redirect(cas);
      }
      throw StateError(url);
    }

    test('途经 CAS 时用 App 的登录，子系统会话存在应用自己的罐子', () async {
      await shared.saveFromResponse(Uri.parse('https://cas.ruc.edu.cn/cas/'), [Cookie('CASTGC', 'TGT-1')..path = '/cas']);
      // App 自己在教务也有会话：不该被应用拿去用。
      await shared.saveFromResponse(Uri.parse('https://jw.ruc.edu.cn/'), [Cookie('JSESSIONID', 'main')..path = '/']);
      final server = _Server((o, cookie, _) => jw(o, cookie));
      final net = fetcher(server);
      final app = _Caller('app:a', {'school:jw.ruc.edu.cn'});

      final r = await net.fetch(app, {'url': page});
      expect(r['text'], 'GET 成绩');
      expect(r['url'], page);
      expect(server.requests.first.cookie, isNot(contains('main')));
      expect((await appJars['app:a']!.loadForRequest(Uri.parse(page))).map((c) => c.value), ['app1']);
      expect((await shared.loadForRequest(Uri.parse(page))).map((c) => c.value), ['main']);
      // 应用的罐子里没有 CAS 的票。
      expect(await appJars['app:a']!.loadForRequest(Uri.parse('https://cas.ruc.edu.cn/cas/login')), isEmpty);
    });

    test('登录时的来回跳不再问同一个系统；从统一认证去别的系统要先允许，票据也不去取', () async {
      const jw = 'https://jw.ruc.edu.cn';
      final server = _Server((o, cookie, _) => switch (o.uri) {
        Uri(host: 'cas.ruc.edu.cn', queryParameters: {'service': final String s}) => _redirect('$s?ticket=ST-1'),
        Uri(host: 'me.example.com') => _redirect('$jw/a'),
        Uri(host: 'card.ruc.edu.cn') => _redirect('https://cas.ruc.edu.cn/cas/login?service=$jw/cb'),
        Uri(path: '/cb') => _redirect('$jw/a', cookies: ['SID=1; Path=/']),
        _ when !cookie.contains('SID=1') => _redirect('https://cas.ruc.edu.cn/cas/login?service=$jw/cb'),
        _ => _ok('成绩'),
      });
      final net = fetcher(server);
      const scopes = {'net:me.example.com', 'school:jw.ruc.edu.cn', 'school:card.ruc.edu.cn'};
      final app = _App('app:login', scopes);
      expect((await net.fetch(app, {'url': 'https://me.example.com/'}))['status'], 200);
      expect(app.asked, ['jw.ruc.edu.cn']);

      server.requests.clear();
      final other = _App('app:other', scopes, refused: {'jw.ruc.edu.cn'});
      expect(await error(net.fetch(other, {'url': 'https://card.ruc.edu.cn/'})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.notPermitted));
      expect([for (final r in server.requests) Uri.parse(r.url).host], ['card.ruc.edu.cn']);
    });

    test('POST 被送去登录：领回会话后把原请求重发一次', () async {
      await shared.saveFromResponse(Uri.parse('https://cas.ruc.edu.cn/cas/'), [Cookie('CASTGC', 'TGT-1')..path = '/cas']);
      final server = _Server((o, cookie, _) => jw(o, cookie));
      final net = fetcher(server);
      final r = await net.fetch(_Caller('app:a', {'school:jw.ruc.edu.cn'}),
          {'url': page, 'method': 'POST', 'body': base64Encode(utf8.encode('q=1'))});
      expect(r['text'], 'POST 成绩');
      expect(server.requests.last.body, 'q=1');
    });

    test('没登录、要二次验证时报相应的错误码', () async {
      final net = fetcher(_Server((o, cookie, _) => jw(o, cookie, loginPage: '<form>登录</form>')));
      final app = _Caller('app:a', {'school:jw.ruc.edu.cn'});
      expect(await error(net.fetch(app, {'url': page})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.notSignedIn));

      final net2 = fetcher(_Server((o, cookie, _) =>
          jw(o, cookie, loginPage: '<input type="hidden" name="_eventId" value="doubleSubmit">')));
      expect(await error(net2.fetch(app, {'url': page})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.needsVerification));
    });

    test('应用自己从统一认证起头：只认 cas/login?service=声明过的系统，带着票据跳回', () async {
      await shared.saveFromResponse(Uri.parse('https://cas.ruc.edu.cn/cas/'), [Cookie('CASTGC', 'TGT-1')..path = '/cas']);
      final server = _Server((o, cookie, _) {
        final url = o.uri.toString();
        if (url.startsWith('https://cas.ruc.edu.cn/cas/login')) return _redirect('https://lib.ruc.edu.cn/back?ticket=ST-9');
        if (url.startsWith('https://lib.ruc.edu.cn/back')) return _ok('<script>换令牌</script>');
        throw StateError(url);
      });
      final net = fetcher(server);
      final app = _Caller('app:a', {'school:lib.ruc.edu.cn'});
      const login = 'https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2Flib.ruc.edu.cn%2Fback';
      final r = await net.fetch(app, {'url': login});
      expect(r['url'], 'https://lib.ruc.edu.cn/back?ticket=ST-9');
      expect(server.requests.first.cookie, contains('CASTGC=TGT-1'));
      // 应用的罐子里没有 CAS 的票。
      expect(await appJars['app:a']!.loadForRequest(Uri.parse('https://cas.ruc.edu.cn/cas/login')), isEmpty);

      for (final bad in [
        'https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2Fjw.ruc.edu.cn%2F',
        'https://cas.ruc.edu.cn/cas/logout',
        '$login&renew=true',
      ]) {
        expect(await error(net.fetch(app, {'url': bad})),
            isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied), reason: bad);
      }
      expect(await error(net.fetch(app, {'url': login, 'method': 'POST'})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied));
      expect(await error(net.fetch(_Caller('app:a', {'net:lib.ruc.edu.cn'}), {'url': login})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied));
    });

    test('manual 模式下登录的那几跳也代走', () async {
      await shared.saveFromResponse(Uri.parse('https://cas.ruc.edu.cn/cas/'), [Cookie('CASTGC', 'TGT-1')..path = '/cas']);
      final net = fetcher(_Server((o, cookie, _) => jw(o, cookie)));
      final r = await net.fetch(_Caller('app:a', {'school:jw.ruc.edu.cn'}), {'url': page, 'redirect': 'manual'});
      // 停在子系统自己发的跳转上（换完票回原页），交给应用。
      expect(r['status'], 302);
      expect(r['url'], startsWith(sso));
    });

    test('没被拦过的系统不带网关凭证；http 被拦时换 https 再发', () async {
      const gate = 'https://webvpn.ruc.edu.cn/login/index?redirect_authurl=x';
      await shared.saveFromResponse(Uri.parse('https://webvpn.ruc.edu.cn/'), [
        Cookie('HuauAuthName', 'v1')..domain = '.ruc.edu.cn'..path = '/',
        Cookie('HuauAuthNameLogin', 'v2')..domain = '.ruc.edu.cn'..path = '/',
      ]);
      final seen = <String>[];
      final net = fetcher(_Server((o, cookie, _) {
        seen.add('${o.uri} ${cookie.contains('HuauAuth')}');
        if (o.uri.host == 'open.ruc.edu.cn') return _ok('open');
        return cookie.contains('HuauAuthNameLogin=v2') ? _ok('data') : _redirect(gate);
      }));
      final app = _Caller('app:a', {'school:open.ruc.edu.cn', 'school:shut.ruc.edu.cn'});
      expect((await net.fetch(app, {'url': 'https://open.ruc.edu.cn/'}))['text'], 'open');
      expect((await net.fetch(app, {'url': 'http://shut.ruc.edu.cn/'}))['text'], 'data');
      expect(seen, [
        'https://open.ruc.edu.cn/ false',
        'http://shut.ruc.edu.cn/ false',
        'https://shut.ruc.edu.cn/ false',
        'https://shut.ruc.edu.cn/ true',
      ]);
    });

    test('校外被 WebVPN 拦下：用 App 的登录过网关再重发；匿名声明的不代登录', () async {
      await shared.saveFromResponse(Uri.parse('https://cas.ruc.edu.cn/cas/'), [Cookie('CASTGC', 'TGT-1')..path = '/cas']);
      const gate = 'https://webvpn.ruc.edu.cn/login/index?redirect_authurl=x';
      final server = _Server((o, cookie, _) {
        final url = o.uri.toString();
        if (url == 'https://webvpn.ruc.edu.cn/huauauth/caslogin') {
          return _redirect('https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2Fwebvpn.ruc.edu.cn%2Fhuauauth%2Fcaslogin');
        }
        if (url.startsWith('https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2Fwebvpn')) {
          return _redirect('https://webvpn.ruc.edu.cn/admin/index', cookies: [
            'HuauAuthName=v1; Domain=.ruc.edu.cn; Path=/',
            'HuauAuthNameLogin=v2; Domain=.ruc.edu.cn; Path=/',
          ]);
        }
        if (url == 'https://webvpn.ruc.edu.cn/admin/index') return _ok('portal');
        if (!cookie.contains('HuauAuthNameLogin=v2')) return _redirect(gate);
        return jw(o, cookie);
      });
      final net = fetcher(server);
      final r = await net.fetch(_Caller('app:a', {'school:jw.ruc.edu.cn'}), {'url': page});
      expect(r['text'], 'GET 成绩');
      // 网关的凭据在 App 的罐子里，应用的罐子里没有。
      expect((await shared.loadForRequest(Uri.parse(page))).map((c) => c.name), containsAll(['HuauAuthName', 'HuauAuthNameLogin']));
      expect((await appJars['app:a']!.loadForRequest(Uri.parse(page))).map((c) => c.name), ['JSESSIONID']);

      final anonymous = _Caller('app:b', {'net:jw.ruc.edu.cn'});
      final net2 = fetcher(_Server((_, _, _) => _redirect(gate)));
      expect(await error(net2.fetch(anonymous, {'url': page})),
          isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied));
    });
  });
}
