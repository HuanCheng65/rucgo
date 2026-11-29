import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';

/// 校外经 WebVPN 网关取数。
///
/// 跳转与 Set-Cookie 取自 2026-11-29 在校外出口对资助中心与网关的实测，Cookie 值
/// 换成了假的。
void main() {
  const zz = 'https://zz.ruc.edu.cn/';
  const gate = 'https://webvpn.ruc.edu.cn/login/index'
      '?redirect_authurl=https%3A%2F%2Fzz.ruc.edu.cn%2F';
  const signIn = 'https://webvpn.ruc.edu.cn/huauauth/caslogin';
  const casLogin = 'https://cas.ruc.edu.cn/cas/login'
      '?service=https%3A%2F%2Fwebvpn.ruc.edu.cn%2Fhuauauth%2Fcaslogin';
  const ticketed = '$signIn?ticket=ST-1-casruceducn';
  const portal = 'https://webvpn.ruc.edu.cn/admin/index';

  /// 网关登录成功的那一跳：发两个作用于整个 .ruc.edu.cn 的 Cookie，跳进门户。
  /// `Expires` 的两位数年份与分号后不留空格都照实测原样。
  _Reply signedIn() => _redirect(portal, cookies: const [
        'HuauAuthName=aa01;domain=.ruc.edu.cn;Path=/;Expires=Mon, 29-Nov-49 09:51:51 GMT',
        'HuauAuthNameLogin=bb02;domain=.ruc.edu.cn;Path=/;Expires=Mon, 29-Nov-49 09:51:51 GMT',
      ]);

  test('被网关拦下时先用 CAS 登录网关，再重发原请求', () async {
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate), _html('<title>学生资助管理中心</title>')],
      signIn: [_redirect(casLogin)],
      casLogin: [_redirect(ticketed)],
      ticketed: [signedIn()],
      portal: [_html('<title>中国人民大学</title>')],
    });
    final jar = CookieJar();

    final response =
        await _client(adapter, jar).fetch(Uri.parse(zz), portalSystem);

    expect('${response.data}', contains('学生资助管理中心'));
    expect(adapter.requested, [zz, signIn, casLogin, ticketed, portal, zz]);
    // 两个 Cookie 都要对网关以外的主机生效，重发的那次才带得上。
    final sent = await jar.loadForRequest(Uri.parse(zz));
    expect({for (final c in sent) c.name: c.value},
        {'HuauAuthName': 'aa01', 'HuauAuthNameLogin': 'bb02'});
  });

  test('CAS 没登录时报网关的会话失效，由界面唤起 CAS 登录', () async {
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate)],
      signIn: [_redirect(casLogin)],
      casLogin: [_html('<form id="fm1">')],
    });

    await expectLater(
      _client(adapter).fetch(Uri.parse(zz), portalSystem),
      throwsA(isA<SessionExpired>()
          .having((e) => e.system, 'system', webvpnSystem)
          .having((e) => e.provider, 'provider', casProvider)),
    );
  });

  test('CAS 要二次身份验证时报二次验证，不报凭据失效', () async {
    // 2026-11-29 用户在校外用移动数据探测 WebVPN：CAS 认得人，回的是二次验证页。
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate)],
      signIn: [_redirect(casLogin)],
      casLogin: [
        _html('<form id="fm1" action="/cas/login?service=x" method="post">'
            '<div class="secentIndentity-tip-mobile-title">二次身份验证</div>'
            '<input type="hidden" name="_eventId" value="doubleSubmit" /></form>'),
      ],
    });

    await expectLater(
      _client(adapter).fetch(Uri.parse(zz), portalSystem),
      throwsA(isA<SecondFactorRequired>()
          .having((e) => e.system, 'system', webvpnSystem)),
    );
  });

  test('普通的 CAS 登录页仍是凭据失效', () async {
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate)],
      signIn: [_redirect(casLogin)],
      casLogin: [
        _html('<form id="fm1"><input type="hidden" name="_eventId" value="submit"/></form>'),
      ],
    });

    await expectLater(
      _client(adapter).fetch(Uri.parse(zz), portalSystem),
      throwsA(isA<SessionExpired>()
          .having((e) => e is SecondFactorRequired, 'second factor', isFalse)),
    );
  });

  test('网关登录停在门户以外的地方时直接报错，写明停在哪里', () async {
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate)],
      signIn: [_redirect(casLogin)],
      casLogin: [_redirect(ticketed)],
      ticketed: [_html('请求缓慢或异常、请重试！')],
    });

    await expectLater(
      _client(adapter).fetch(Uri.parse(zz), portalSystem),
      throwsA(isA<StateError>()
          .having((e) => e.message, 'message', contains(ticketed))),
    );
  });

  test('登录网关之后仍被拦就报错，不反复登录', () async {
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate)],
      signIn: [_redirect(casLogin)],
      casLogin: [_redirect(ticketed)],
      ticketed: [signedIn()],
      portal: [_html('<title>中国人民大学</title>')],
    });

    await expectLater(
      _client(adapter).fetch(Uri.parse(zz), portalSystem),
      throwsA(isA<StateError>()
          .having((e) => e.message, 'message', contains('仍被网关拦'))),
    );
    expect(adapter.requested.where((u) => u == signIn), hasLength(1));
  });

  test('几个请求同时被拦，网关只登录一次', () async {
    const xljk = 'https://xljk.ruc.edu.cn/';
    final adapter = _ScriptedAdapter({
      zz: [_redirect(gate), _html('zz')],
      xljk: [
        _redirect('https://webvpn.ruc.edu.cn/login/index'
            '?redirect_authurl=https%3A%2F%2Fxljk.ruc.edu.cn%2F'),
        _html('xljk'),
      ],
      signIn: [_redirect(casLogin)],
      casLogin: [_redirect(ticketed)],
      ticketed: [signedIn()],
      portal: [_html('<title>中国人民大学</title>')],
    });
    final client = _client(adapter);

    final both = await Future.wait([
      client.fetch(Uri.parse(zz), portalSystem),
      client.fetch(Uri.parse(xljk), portalSystem),
    ]);

    expect([for (final r in both) '${r.data}'], ['zz', 'xljk']);
    expect(adapter.requested.where((u) => u == signIn), hasLength(1));
  });

  test('JSON 接口被拦时同样登录后重发', () async {
    const api = 'https://v.ruc.edu.cn/campus/Index/todo';
    final adapter = _ScriptedAdapter({
      api: [
        _redirect('https://webvpn.ruc.edu.cn/login/index'
            '?redirect_authurl=https%3A%2F%2Fv.ruc.edu.cn%2Fcampus%2FIndex%2Ftodo'),
        _json('{"e":0}'),
      ],
      signIn: [_redirect(casLogin)],
      casLogin: [_redirect(ticketed)],
      ticketed: [signedIn()],
      portal: [_html('<title>中国人民大学</title>')],
    });

    final response = await _client(adapter)
        .postJson(Uri.parse(api), const {'a': 1}, campusSystem);

    expect(response.data, {'e': 0});
  });

  test('网关轮换的 Cookie 在落盘的罐子里只留最新一份', () async {
    // 网关在每个代理站点的响应上都换发 HuauAuthName。网关只认请求里先出现的那个，
    // 罐子里要是攒下几份，旧的排在前面就过不去（2026-11-29 实测）。
    final dir = Directory.systemTemp.createTempSync('rucgo_webvpn');
    addTearDown(() => dir.deleteSync(recursive: true));
    final jar = LatestValueJar(PersistCookieJar(
        persistSession: true, storage: FileStorage('${dir.path}/')));

    Cookie issued(String value) => Cookie.fromSetCookieValue('HuauAuthName=$value;'
        'domain=.ruc.edu.cn;Path=/;Expires=Mon, 29-Nov-49 09:51:51 GMT');
    await jar.saveFromResponse(Uri.parse(signIn), [issued('first')]);
    await jar.saveFromResponse(Uri.parse(zz), [issued('second')]);

    final sent = await jar.loadForRequest(Uri.parse('https://v.ruc.edu.cn/'));
    expect([for (final c in sent) '${c.name}=${c.value}'], ['HuauAuthName=second']);
  });

  group('从网页采来的网关 Cookie 与原生领的那份是同一条', () {
    // 网页里过了二次验证，网关的 Cookie 在 WebView 那边；采过来要替换掉原生那份，
    // 而不是在某个主机上另存一份——网关只认请求里先出现的那个。
    (LatestValueJar, Directory) persisted() {
      final dir = Directory.systemTemp.createTempSync('rucgo_webvpn');
      return (
        LatestValueJar(PersistCookieJar(
            persistSession: true, storage: FileStorage('${dir.path}/'))),
        dir,
      );
    }

    Cookie fromGateway(String value) => Cookie.fromSetCookieValue('HuauAuthName=$value;'
        'domain=.ruc.edu.cn;Path=/;Expires=Mon, 29-Nov-49 09:51:51 GMT');
    final cas = Uri.parse('https://cas.ruc.edu.cn/');
    final v = Uri.parse('https://v.ruc.edu.cn/');

    test('采来的后到：替换原生那份', () async {
      final (jar, dir) = persisted();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(Uri.parse(signIn), [fromGateway('native')]);
      await jar.saveFromResponse(
          cas, [SessionStore.harvested('HuauAuthName', 'webview')]);

      final sent = await jar.loadForRequest(v);
      expect([for (final c in sent) '${c.name}=${c.value}'], ['HuauAuthName=webview']);
    });

    test('原生的后到：替换采来的那份', () async {
      final (jar, dir) = persisted();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(
          cas, [SessionStore.harvested('HuauAuthName', 'webview')]);
      await jar.saveFromResponse(Uri.parse(zz), [fromGateway('native')]);

      final sent = await jar.loadForRequest(v);
      expect([for (final c in sent) '${c.name}=${c.value}'], ['HuauAuthName=native']);
    });

    test('别的 Cookie 照旧只属于采集它的主机', () async {
      final (jar, dir) = persisted();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(cas, [SessionStore.harvested('CASTGC', 'tgc')]);

      expect(await jar.loadForRequest(v), isEmpty);
      expect([for (final c in await jar.loadForRequest(cas)) c.name], ['CASTGC']);
    });
  });

  test('没被拦的请求不碰网关', () async {
    final adapter = _ScriptedAdapter({
      zz: [_html('zz')],
    });

    await _client(adapter).fetch(Uri.parse(zz), portalSystem);

    expect(adapter.requested, [zz]);
  });
}

RucHttp _client(_ScriptedAdapter adapter, [CookieJar? jar]) =>
    RucHttp(jar: jar ?? CookieJar(), userAgent: 'test', adapter: adapter);

/// 响应每次现造：[ResponseBody] 是一条只能消费一次的流。
typedef _Reply = ResponseBody Function();

_Reply _redirect(String location, {List<String> cookies = const []}) =>
    () => ResponseBody.fromString('', 302, headers: {
          'location': [location],
          if (cookies.isNotEmpty) 'set-cookie': cookies,
        });

_Reply _html(String body) => () => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: ['text/html']
    });

_Reply _json(String body) => () => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType]
    });

/// 按地址回放预设响应。同一地址排多条时依次取用，排到最后一条后固定重复它。
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.script);

  final Map<String, List<_Reply>> script;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final url = options.uri.toString();
    requested.add(url);
    final queue = script[url];
    if (queue == null || queue.isEmpty) {
      throw StateError('测试脚本未准备该地址的响应：$url');
    }
    return (queue.length == 1 ? queue.first : queue.removeAt(0))();
  }

  @override
  void close({bool force = false}) {}
}
