import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/credentials.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';

/// 会话判据与模块初始化的回归测试。
///
/// 用例里的状态码、跳转与响应体取自 2026-09-01 对四个系统的实测，不是构造的样例。
/// 学校一旦改动这些行为，这里会先失败，而不是等到线上取数拿回一堆登录页 HTML。
void main() {
  group('终点判据：停在登录页才算失效', () {
    final atCasLogin = terminatesAt('cas.ruc.edu.cn', '/cas/login');
    final atTiupLogin = terminatesAt('v.ruc.edu.cn', '/account/login');

    test('门户与研究生系统未登录时都停在 CAS 登录页', () {
      expect(
        atCasLogin(
          Uri.parse('https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2F'
              'yjs2.ruc.edu.cn%2Fgsapp%2Fsys%2Fwdkbapp%2Fwdkcb%2FinitXsxx.do'),
          _plain(200),
        ),
        isTrue,
      );
    });

    test('终点是业务系统时不算失效', () {
      expect(
        atCasLogin(
          Uri.parse(
              'https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/wdkcb/initXsxx.do'),
          _plain(200),
        ),
        isFalse,
      );
    });

    test('两个认证方的登录页互不误判', () {
      final tiupLogin = Uri.parse('https://v.ruc.edu.cn/account/login?x=1');
      final casLogin = Uri.parse('https://cas.ruc.edu.cn/cas/login?service=x');
      expect(atCasLogin(tiupLogin, _plain(200)), isFalse);
      expect(atTiupLogin(casLogin, _plain(200)), isFalse);
      expect(atTiupLogin(tiupLogin, _plain(200)), isTrue);
    });

    test('微人大的终点是 /account/login，不是链条首跳的 /Login', () {
      expect(
        atTiupLogin(
            Uri.parse('https://v.ruc.edu.cn/Login?url=%2Fcampus'), _plain(200)),
        isFalse,
      );
    });
  });

  group('JSON 错误码判据：本科教务不重定向也不返回 401', () {
    final unauth = jsonErrorCode('security.httpstatu.401');
    final assertJson = Uri.parse('https://jw.ruc.edu.cn/secService/assert.json');

    test('未登录时 HTTP 200 但正文带 401 错误码', () {
      expect(
        unauth(
          assertJson,
          _plain(200, data: const {
            'errorCode': 'security.httpstatu.401.1006',
            'data': {'service': 'https://v.ruc.edu.cn/oauth2/authorize'}
          }),
        ),
        isTrue,
      );
    });

    test('正常业务响应不算失效', () {
      expect(
        unauth(
            assertJson,
            _plain(200, data: const {
              'data': {
                'userInfo': {'userName': 'x'}
              }
            })),
        isFalse,
      );
    });

    test('非 JSON 正文不算失效', () {
      expect(unauth(assertJson, _plain(200, data: '<html>')), isFalse);
    });
  });

  group('凭据传递方式', () {
    test('本科教务的凭据来自本地存储，不是 Cookie', () {
      expect(undergraduateSystem.credential, isA<StorageTokenTransport>());
      final transport =
          undergraduateSystem.credential as StorageTokenTransport;
      expect(transport.storageKey, 'qzdatasoft');
      expect(transport.headerName, 'token');
      // 只带凭据头会返回 security.RequestHolder.app.isNull，必须同时带 app。
      expect(transport.extraHeaders, containsPair('app', 'PCWEB'));
    });

    test('其余系统由 Cookie 罐自动携带', () {
      for (final system in [portalSystem, graduateSystem, campusSystem]) {
        expect(system.credential, isA<CookieTransport>(),
            reason: system.id.name);
      }
    });

    test('两份智慧场馆挂在不同的认证方下', () {
      // 同一套产品、同一份签名常量，认证方却不同：easybook 的入口 302 去
      // v.ruc.edu.cn/oauth2/authorize，cgyy 去 cas.ruc.edu.cn/cas/oauth2.0/
      // authorize。参数化时把认证方一起写死过就会全指向同一处。
      expect(easybookSystem.provider, same(tiupProvider));
      expect(sportsVenueSystem.provider, same(casProvider));

      for (final system in [easybookSystem, sportsVenueSystem]) {
        expect(system.credential, isA<OAuthTicketTransport>(),
            reason: system.id.name);
      }
    });
  });

  group('智慧场馆的地址', () {
    // 接口前缀 /venue-server 少一段就是 404，而 404 在这套系统里看不出是地址写错
    // 了——它的失败一律是 HTTP 200 加一个响应体里的 code。用 Uri.resolve 拼地址
    // 正好会丢掉这一段（基址结尾没有斜杠，resolve 把 venue-server 当文件名替换
    // 掉），2026-09-01 在模拟器上踩到过。
    Map<String, Uri> urlsOf(RemoteSystem system) {
      final transport = system.credential as OAuthTicketTransport;
      return {
        '探针': system.probe,
        '握手入口': transport.entry,
        '换取令牌': transport.exchange,
      };
    }

    for (final system in [easybookSystem, sportsVenueSystem]) {
      final urls = urlsOf(system);

      test('${system.id.name} 的地址都在 /venue-server 之下', () {
        for (final entry in urls.entries) {
          expect(entry.value.path, startsWith('/venue-server/'),
              reason: entry.key);
        }
      });

      test('${system.id.name} 的地址都签得出名', () {
        // 签名器拒绝不在基址之下的地址，拿它当第二道闸：地址写错，这里就抛。
        // 参数化之后还多守一件事——两份部署各自的签名器都指向自己的域名。
        final signer = system.signer!;

        for (final url in urls.values) {
          expect(() => signer(url, null), returnsNormally, reason: '$url');
        }
      });

      test('${system.id.name} 的地址都指向它自己的域名', () {
        final host = system.probe.host;

        for (final entry in urls.entries) {
          expect(entry.value.host, host, reason: entry.key);
        }
      });
    }

    test('两份部署的域名不同', () {
      expect(easybookSystem.probe.host, isNot(sportsVenueSystem.probe.host));
    });
  });

  group('智慧场馆的失效判据', () {
    final needsLogin = sportsVenueSystem.isUnauthenticated;
    final probe = sportsVenueSystem.probe;

    test('408 与 406 都是会话没了', () {
      for (final code in [408, 406]) {
        expect(
          needsLogin(probe, _plain(200, data: {'code': code, 'm': '请登录后访问'})),
          isTrue,
          reason: '$code',
        );
      }
    });

    test('401 只有带 toLogin 才算未登录', () {
      expect(
        needsLogin(
            probe,
            _plain(200, data: const {
              'code': 401,
              'data': {'toLogin': 1}
            })),
        isTrue,
      );
      // 不带 toLogin 的 401 是「已登录但无权」，请用户再登录一次也解决不了。
      expect(
        needsLogin(probe, _plain(200, data: const {'code': 401, 'data': null})),
        isFalse,
      );
    });

    test('400 不算失效——那是签名算错了', () {
      // 把它当成会话失效，用户会被反复请去登录，而真正的毛病在签名那一层，
      // 一次也照不到。
      expect(
        needsLogin(probe,
            _plain(200, data: const {'code': 400, 'message': '请求参数错误'})),
        isFalse,
      );
    });

    test('成功不算失效', () {
      expect(needsLogin(probe, _plain(200, data: const {'code': 200})), isFalse);
    });
  });

  group('跨跳转与模块初始化', () {
    const probe = 'https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/wdkcb/initXsxx.do';
    const casLogin = 'https://cas.ruc.edu.cn/cas/login?service=x';

    test('途经 CAS 登录页再跳回业务系统，不算失效', () async {
      // 这正是持有票据时的换票流程。把判据挂在中间跳转上会在第一跳就抛过期，
      // 使得除刚登录的那个系统之外全部被误判为未登录。
      final adapter = _ScriptedAdapter({
        probe: [_redirect(casLogin)],
        casLogin: [_redirect('$probe?ticket=ST-123')],
        '$probe?ticket=ST-123': [_json('{"code":"0"}')],
      });

      final response =
          await _client(adapter).fetch(Uri.parse(probe), graduateSystem);

      expect(response.statusCode, 200);
      expect(adapter.requested, hasLength(3));
    });

    test('同一站点从 https 跳到 http 时换回 https，否则 Secure 的会话 Cookie 不发、绕回登录', () async {
      // 学务中心：/me 跳到 http://xwzx.ruc.edu.cn/campus。浏览器自己升级成
      // https，我们照做；别的主机上的 http 跳转原样跟随。
      const me = 'https://xwzx.ruc.edu.cn/me';
      final adapter = _ScriptedAdapter({
        me: [_redirect('http://xwzx.ruc.edu.cn/campus')],
        'https://xwzx.ruc.edu.cn/campus': [_redirect('http://go.ruc.edu.cn/index.html')],
        'http://go.ruc.edu.cn/index.html': [_html('<!DOCTYPE html>')],
      });
      await _client(adapter).trace(Uri.parse(me));
      expect(adapter.requested, [me, 'https://xwzx.ruc.edu.cn/campus', 'http://go.ruc.edu.cn/index.html']);
    });

    test('学务中心冷启动的长登录链（十几跳）走得完，不被当成循环', () async {
      // 2026-11-29 量的冷启动链：自家 SSO → 自家 OAuth → /account/login → /auth/login
      // → CAS OAuth → CAS 回调 → 自家回调 → /sso/callback → / → /me → /campus。
      const api = 'https://xwzx.ruc.edu.cn/campus/v2/getlist?type=coming';
      final hops = [for (var i = 0; i < 12; i++) 'https://xwzx.ruc.edu.cn/hop$i'];
      final adapter = _ScriptedAdapter({
        api: [_redirect(hops.first), _json('{"code":0,"data":{"count":0,"data":[]}}')],
        for (var i = 0; i < hops.length - 1; i++) hops[i]: [_redirect(hops[i + 1])],
        hops.last: [_redirect('https://xwzx.ruc.edu.cn/campus')],
        'https://xwzx.ruc.edu.cn/campus': [_html('<!DOCTYPE html>')],
      });
      final response = await _client(adapter).fetch(Uri.parse(api), studentAffairsSystem);
      expect(response.data, isA<Map>());
    });

    test('学务中心：登录链走完落在首页，原请求再发一次拿到数据', () async {
      const api = 'https://xwzx.ruc.edu.cn/campus/v2/getlist?type=new';
      const sso = 'https://xwzx.ruc.edu.cn/sso/callback?code=x';
      final adapter = _ScriptedAdapter({
        api: [_redirect(sso), _json('{"code":0,"data":{"count":0,"data":[]}}')],
        sso: [_redirect('https://xwzx.ruc.edu.cn/me')],
        'https://xwzx.ruc.edu.cn/me': [_redirect('http://xwzx.ruc.edu.cn/campus')],
        'https://xwzx.ruc.edu.cn/campus': [_html('<!DOCTYPE html>')],
      });

      final response = await _client(adapter).fetch(Uri.parse(api), studentAffairsSystem);

      expect(response.data, isA<Map>());
      expect(adapter.requested, [
        api,
        sso,
        'https://xwzx.ruc.edu.cn/me',
        'https://xwzx.ruc.edu.cn/campus',
        // 落在首页：走一次引导（就是首页），再把原请求发一次。
        'https://xwzx.ruc.edu.cn/campus',
        api,
      ]);
    });

    test('停在 CAS 登录页时抛出 SessionExpired，且不尝试模块初始化', () {
      final adapter = _ScriptedAdapter({
        probe: [_redirect(casLogin)],
        casLogin: [_html('<!DOCTYPE html>')],
      });

      expect(
        () => _client(adapter).fetch(Uri.parse(probe), graduateSystem),
        throwsA(isA<SessionExpired>()
            .having((e) => e.terminal.toString(), 'terminal', casLogin)),
      );
    });

    test('表单 POST 撞上跳转时先把会话领回来，再把它重发一次', () async {
      // 2026-09-05 真机踩到：课表页第一次打开就说「需要重新登录」，而用户一直是
      // 登录着的。子系统的会话是在那串 302 里被签发的——GET 跟随重定向顺手就领了
      // 回来，POST 不跟随，于是每次都停在认证方的登录页。只发 POST 的模块因此
      // 永远建不起自己的会话。
      const post = 'https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/bykb/loadXskbData.do';
      final adapter = _ScriptedAdapter({
        post: [_redirect(casLogin), _json('{"code":1}')],
        casLogin: [_redirect('$probe?ticket=ST-123')],
        '$probe?ticket=ST-123': [_html('<!DOCTYPE html>')],
      });

      final response = await _client(adapter)
          .postForm(Uri.parse(post), const {'XNXQDM': '20261'}, graduateSystem);

      expect(response.statusCode, 200);
      // 沿链条走的是 GET，不是把表单重发给认证方；走完之后这个 POST 再发一次。
      expect(adapter.requested,
          [post, casLogin, '$probe?ticket=ST-123', post]);
    });

    test('领过一轮仍然停在登录页，才算真的没登录', () async {
      const post = 'https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/bykb/loadXskbData.do';
      final adapter = _ScriptedAdapter({
        post: [_redirect(casLogin)],
        casLogin: [_html('<!DOCTYPE html>')],
      });

      await expectLater(
        _client(adapter)
            .postForm(Uri.parse(post), const <String, String>{}, graduateSystem),
        throwsA(isA<SessionExpired>()
            .having((e) => e.terminal.toString(), 'terminal', casLogin)),
      );
    });

    test('403 表示模块未初始化：重放初始化地址后自行重试，用户无感', () async {
      // 2026-09-01 真机实测的行为：登录后首次调用返回 403，请求一次模块自身的
      // 页面之后，同一接口返回数据。
      final bootstrapUrl = graduateSystem.bootstrap!.toString();
      final adapter = _ScriptedAdapter({
        probe: [
          _withStatus('<html>403</html>', 403),
          _json('{"data":[{"XH":"0000000000"}]}'),
        ],
        bootstrapUrl: [_html('<!DOCTYPE html>')],
      });

      final response =
          await _client(adapter).fetch(Uri.parse(probe), graduateSystem);

      expect(response.statusCode, 200);
      expect(adapter.requested, [probe, bootstrapUrl, probe]);
    });

    test('初始化之后仍返回 403 则抛出，不反复重试', () {
      final bootstrapUrl = graduateSystem.bootstrap!.toString();
      final adapter = _ScriptedAdapter({
        probe: [_withStatus('<html>403</html>', 403)],
        bootstrapUrl: [_html('<!DOCTYPE html>')],
      });

      expect(
        () => _client(adapter).fetch(Uri.parse(probe), graduateSystem),
        throwsA(isA<StateError>()),
      );
    });

    test('本科教务没有初始化地址：凭据不在 Cookie 里，只能重新登录', () async {
      // 曾尝试由原生重放它的 OAuth 回调入口换票，链条走到 CAS 即失败
      // （oauth20_callbackUrl is missing from the session）；且即便走通也无意义。
      expect(undergraduateSystem.bootstrap, isNull);

      final probeUrl = undergraduateSystem.probe.toString();
      final adapter = _ScriptedAdapter({
        probeUrl: [_json('{"errorCode":"security.httpstatu.401.1006"}')],
      });

      await expectLater(
        _client(adapter).fetch(undergraduateSystem.probe, undergraduateSystem),
        throwsA(isA<SessionExpired>()),
      );
      expect(adapter.requested, [probeUrl]);
    });
  });
}

RucHttp _client(_ScriptedAdapter adapter) =>
    RucHttp(jar: CookieJar(), userAgent: 'test', adapter: adapter);

Response<dynamic> _plain(int status, {Object? data}) => Response<dynamic>(
      requestOptions: RequestOptions(path: '/'),
      statusCode: status,
      data: data,
    );

/// 响应必须每次现造：[ResponseBody] 内部是一条只能消费一次的流，同一实例被请求
/// 两次会抛「已被监听」。而换票链条里同一个地址被请求多次是常态。
typedef _Reply = ResponseBody Function();

_Reply _redirect(String location) => () => ResponseBody.fromString('', 302,
        headers: {
          'location': [location]
        });

_Reply _json(String body) => () => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType]
    });

_Reply _html(String body) => () => _withStatus(body, 200)();

_Reply _withStatus(String body, int status) =>
    () => ResponseBody.fromString(body, status, headers: {
          Headers.contentTypeHeader: ['text/html']
        });

/// 按地址回放预设响应。同一地址可以排多条，按请求顺序依次取用——模块初始化的
/// 流程需要「同一个接口先失败后成功」。排到最后一条后固定重复它。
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
