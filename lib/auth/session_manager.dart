import 'dart:io' as io;

import 'package:dio/dio.dart';

import '../net/http_client.dart';
import 'credentials.dart';
import 'request_signing.dart';
import 'session_store.dart';
import 'topology.dart';

/// 取数的唯一入口。
///
/// 凭据从哪里来、以什么方式随请求发出、模块要不要先初始化，对调用方一律不可见。
/// 上层只管说「我要这个系统的这个接口」，剩下的在这里解决。唯一无法隐藏的是
/// 用户重新登录——凭据真的失效时抛出 [SessionExpired]，由界面层唤起登录。
class SessionManager {
  SessionManager({
    required this.store,
    required this.http,
    this.readStorage = readWebStorage,
    this.webView = true,
  });

  final SessionStore store;
  final RucHttp http;

  /// 能不能碰 WebView：从它那里重采登录态、读它的本地存储。后台取数时为 false——
  /// 后台没有界面，WebView 能否在那里起来也没有验证过。那时会话失效就直接抛
  /// [SessionExpired]，凭据在本地存储里的系统（本科教务）根本取不了。
  final bool webView;

  /// 从 WebView 本地存储取凭据的办法，默认即 [readWebStorage]。测试换掉它，
  /// 不必起 WebView。
  final StorageReader readStorage;

  /// 已解析出的凭据请求头，按系统缓存。凭据失效时清掉，下次重新读取。
  final _headers = <SystemId, Map<String, String>>{};

  /// 服务端拒掉过的本地存储凭据，按系统记下。重新读取时跳过它，见
  /// [readWebStorage] 的 `rejected`。
  final _rejected = <SystemId, String>{};

  /// 已预置过 Cookie 的系统。
  final _seeded = <SystemId>{};

  Future<Response<dynamic>> get(
    RemoteSystem system,
    Uri url, {
    List<String>? hops,
  }) async {
    await _seed(system);
    return _refreshOnce(system, () async {
      final credential = await _headersFor(system);
      final signed = system.signer?.call(url, null);
      return http.fetch(
        signed?.url ?? url,
        system,
        headers: {...credential, ...?signed?.headers},
        hops: hops,
      );
    });
  }

  /// 不需要登录的接口：照样按系统的要求签名，但不握手、不带凭据。
  ///
  /// 给 cgyy 的场馆人流这类公开数据用：走 [get] 会先为它跑一遍 OAuth 握手，没登录
  /// 的人就看不到本来谁都能看的东西。
  Future<Response<dynamic>> getPublic(RemoteSystem system, Uri url) {
    final signed = system.signer?.call(url, null);
    return http.fetch(signed?.url ?? url, system, headers: {...?signed?.headers});
  }

  /// 同 [get]，但参数放在 JSON 体里。
  Future<Response<dynamic>> post(
    RemoteSystem system,
    Uri url,
    Object body,
  ) async {
    await _seed(system);
    return _refreshOnce(system, () async {
      final credential = await _headersFor(system);
      final signed = _signBody(system, url, body);
      return http.postJson(
        signed?.url ?? url,
        signed?.body ?? body,
        system,
        headers: {...credential, ...?signed?.headers},
      );
    });
  }

  /// 同 [get]，但参数以表单编码放在请求体里。
  ///
  /// **这条路不签名。**需要签名的系统用的都是 JSON 体，走 [post]。真让一个要签名
  /// 的系统从这里发出去，请求会被服务端以「参数错误」拒掉，而那个说法看不出根因，
  /// 不如在这里就说清楚。
  Future<Response<dynamic>> postForm(
    RemoteSystem system,
    Uri url,
    Map<String, String> fields,
  ) async {
    if (system.signer != null) {
      throw ArgumentError.value('$url', 'url',
          '${system.id.name} 的请求要签名，表单编码这条路不签名');
    }
    await _seed(system);
    return _refreshOnce(system, () async {
      final credential = await _headersFor(system);
      return http.postForm(url, fields, system, headers: credential);
    });
  }

  /// 上传文件：多部分表单 POST，不签名（理由同 [postForm]）。[body] 每次现造。
  Future<Response<dynamic>> postMultipart(
    RemoteSystem system,
    Uri url,
    FormData Function() body,
  ) async {
    if (system.signer != null) {
      throw ArgumentError.value('$url', 'url', '${system.id.name} 的请求要签名，上传这条路不签名');
    }
    await _seed(system);
    return _refreshOnce(system, () async {
      final credential = await _headersFor(system);
      return http.postMultipart(url, body, system, headers: credential);
    });
  }

  /// 给一个 POST 的请求体签名。
  ///
  /// 要签名的系统只能发 Map 形式的请求体：摘要是逐个键值拼出来的，别的形状根本
  /// 无从签起。与其让它悄悄发一个签不上名、注定被拒的请求，不如在这里就说清楚。
  SignedRequest? _signBody(RemoteSystem system, Uri url, Object body) {
    final signer = system.signer;
    if (signer == null) return null;
    if (body is! Map<String, Object?>) {
      throw ArgumentError.value(body, 'body',
          '${system.id.name} 的请求要签名，请求体必须是 Map，实际是 ${body.runtimeType}');
    }
    return signer(url, body);
  }

  /// 判定会话失效之前，先把 WebView 里当前的登录态搬过来再试一次。
  ///
  /// **多数「需要重新登录」并不需要用户输密码。**2026-09-01 实测：原生这边说失效，
  /// 用户点了登录，CAS 连密码都没问就放行了——票据授予 Cookie 一直有效，缺的只是
  /// 一份没过期的会话 Cookie。那一下「登录」实际做的事就是重新采集一遍。既然如此，
  /// 就不该为这件事弹出 WebView 惊动用户。
  ///
  /// 只重试一次，且第二次失败照原样抛出：那才是真的没登录过，得让用户去登录。
  Future<T> _refreshOnce<T>(
    RemoteSystem system,
    Future<T> Function() send,
  ) async {
    if (!webView) {
      try {
        return await send();
      } on SessionExpired {
        _forgetRejected(system);
        rethrow;
      }
    }

    try {
      return await send();
    } on SessionExpired catch (expired) {
      // 缓存的凭据头是从旧登录态换来的，一并丢掉，重试时重新握手。
      _forgetRejected(system);
      // 采集的是**失效的那一方**，不一定是本系统的认证方：微人大在校外先要过
      // WebVPN 网关，网关靠的是 CAS。只采微人大的，CAS 那份旧会话补不回来。
      await store.harvest(expired.provider.cookieOrigins);
    }

    try {
      return await send();
    } on SessionExpired {
      // 重试用的凭据同样作废，不能留在缓存里等下一次请求拿去用。
      _forgetRejected(system);
      rethrow;
    }
  }

  /// 丢掉缓存的凭据头。凭据存在本地存储里的，还要记下被拒的那个值：本地存储
  /// 里多半还是它，重读时不跳过就又拿回来了。
  void _forgetRejected(RemoteSystem system) {
    final headers = _headers.remove(system.id);
    if (system.credential case StorageTokenTransport(:final headerName)) {
      if (headers?[headerName] case final token?) _rejected[system.id] = token;
    }
  }

  /// 走一遍某个系统的入口链，返回链条终点的地址。
  ///
  /// 给那种「身份只写在最后一跳地址上」的系统用：校园卡把 `openid` 放在落地地址
  /// 的片段里，[get] 只交出响应体，地址就丢了。终点停在登录页时照样按系统的判据
  /// 抛 [SessionExpired]，并享有同一次静默重采。
  ///
  /// [hops] 给了就逐跳记下「状态码 地址」，供调用方在出错时附上。
  Future<Uri> land(RemoteSystem system, Uri entry, {List<String>? hops}) =>
      _refreshOnce(system, () async {
        hops?.clear();
        final (terminal, response) = await http.trace(entry, hops: hops);
        if (system.isUnauthenticated(terminal, response)) {
          throw sessionExpiredAt(system, entry, terminal, response);
        }
        return terminal;
      });

  /// 探测该系统的会话是否可用。
  Future<Response<dynamic>> probe(RemoteSystem system, {List<String>? hops}) =>
      get(system, system.probe, hops: hops);

  /// 单独走一遍模块初始化地址。
  ///
  /// 正常取数不需要它——[get] 会在需要时自行重放。这里单独暴露只为调试：把初始化
  /// 与取数拆成两次显式操作，才能区分「初始化没走通」和「初始化走通了但接口另有
  /// 原因失败」。
  Future<(Uri, Response<dynamic>)> traceBootstrap(RemoteSystem system,
          {List<String>? hops}) =>
      http.trace(system.bootstrap!, hops: hops);

  /// 报告某个系统凭据的形状，用于排查取回来的值本身是否正确。
  ///
  /// 只给长度与首字符编码，不给内容。首字符编码是关键：若为 34（双引号），说明
  /// 从 WebView 取值时连 JSON 的引号一起带回来了，发出去的凭据就是错的。
  Future<String> describeCredential(RemoteSystem system) async {
    final transport = system.credential;
    switch (transport) {
      case CookieTransport():
        return 'Cookie';
      case StorageTokenTransport():
        final read = await readStorage(
            transport.origin, transport.storageKey,
            atLogin: atLoginPage);
        final raw = read.value;
        if (raw == null) return '未取到 ${transport.storageKey}，页面停在 ${read.page}';
        return '${transport.storageKey} 长度 ${raw.length}，'
            '首字符编码 ${raw.codeUnitAt(0)}，'
            '形如 JWT ${raw.startsWith('eyJ')}';
      case HandshakeTokenTransport():
        final token = await _handshake(system, transport);
        return '握手换得令牌，长度 ${token.length}，'
            '首字符编码 ${token.codeUnitAt(0)}';
      case OAuthTicketTransport():
        final token = await _oauthHandshake(system, transport);
        return 'OAuth 握手换得令牌，长度 ${token.length}，'
            '首字符编码 ${token.codeUnitAt(0)}';
    }
  }

  /// 丢掉缓存的凭据请求头与预置记录，Cookie 不动。换身份时用：凭据是从上一个身份
  /// 的登录态换来的，留着就会拿旧身份去请求。
  void forgetCredentials() {
    _headers.clear();
    _rejected.clear();
    _seeded.clear();
  }

  /// 丢弃全部登录态与缓存的凭据。
  Future<void> clear() async {
    _headers.clear();
    _rejected.clear();
    _seeded.clear();
    await store.clear();
  }

  Future<void> _seed(RemoteSystem system) async {
    if (system.seedCookies.isEmpty || !_seeded.add(system.id)) return;
    await store.jar.saveFromResponse(
      Uri.parse('${system.probe.origin}/'),
      [
        for (final entry in system.seedCookies.entries)
          io.Cookie(entry.key, entry.value),
      ],
    );
  }

  Future<Map<String, String>> _headersFor(RemoteSystem system) async {
    final cached = _headers[system.id];
    if (cached != null) return cached;

    final transport = system.credential;
    switch (transport) {
      case CookieTransport():
        return const {};
      case StorageTokenTransport():
        if (!webView) {
          throw StateError('${system.id.name} 的凭据在 WebView 本地存储里，不碰 WebView 时取不到');
        }
        final read = await readStorage(
            transport.origin, transport.storageKey,
            atLogin: atLoginPage, rejected: _rejected[system.id]);
        final token = read.value;
        if (token == null) {
          // 页面停在登录页：没登录，要用户登录。这里不返回空头硬发一个注定失败的
          // 请求，那只会把原因藏起来。
          throw SessionExpired(system, system.probe, read.page!);
        }

        // 凭据与会话是绑定的，必须成对搬运。
        //
        // 实测：JWT 载荷里的 `sid` 与同一个浏览器上下文里的 `SESSION` Cookie
        // 完全相同。只搬 JWT 不搬 Cookie，等于把一套凭据的一半配上另一套的另
        // 一半，服务端仍判定为没有凭据（`security.httpstatu.401.1006`）。
        await store.harvest([transport.origin]);

        final headers = {
          transport.headerName: token,
          ...transport.extraHeaders,
        };
        _headers[system.id] = headers;
        return headers;
      case HandshakeTokenTransport():
        final headers = {
          transport.headerName: await _handshake(system, transport),
        };
        _headers[system.id] = headers;
        return headers;
      case OAuthTicketTransport():
        final headers = {
          transport.headerName: await _oauthHandshake(system, transport),
        };
        _headers[system.id] = headers;
        return headers;
    }
  }

  /// 跑一遍 OAuth2 授权码握手，换回会话令牌。
  ///
  /// 与 [_handshake] 分开写，不是重复：那边换取是 GET、票据在查询串上；这边是
  /// POST、票据在请求头里，而且换取请求本身也要签名。合成一个要塞进四个开关，
  /// 读的人还得先想清楚每个开关对应哪套流程。
  Future<String> _oauthHandshake(
    RemoteSystem system,
    OAuthTicketTransport transport,
  ) async {
    final (terminal, response) = await http.trace(transport.entry);

    final ticket = terminal.queryParameters[transport.ticketParam];
    if (ticket == null || ticket.isEmpty) {
      if (transport.stalledAtLogin(terminal, response)) {
        throw SessionExpired(system, transport.entry, terminal, response);
      }
      // 带上落地页的开头。停在认证方而不跳转有好几种可能——授权确认页、应用未
      // 注册、回跳地址对不上——光看地址分不出是哪一种，而三者的下一步完全不同。
      // 只取开头一小段：错误页与确认页的头部是模板，不含个人信息。
      final landing = '${response.data}';
      throw StateError('${system.id.name} 的握手停在 $terminal，'
          '没有带回 ${transport.ticketParam}——回跳流程可能已经变了。'
          '落地页 HTTP ${response.statusCode}：'
          '${landing.length > 200 ? '${landing.substring(0, 200)}…' : landing}');
    }

    // 换取的请求体是空对象，票据全靠请求头。空归空，签名照签——这个接口一样认
    // 签名，少了只回一句「请求参数错误」，看不出与票据无关。
    final signed = _signBody(system, transport.exchange, const <String, Object?>{})!;
    final exchanged = await http.postJson(
      signed.url,
      signed.body,
      system,
      headers: {...signed.headers, transport.ticketHeader: ticket},
    );

    final body = exchanged.data;
    if (body is! Map) {
      throw StateError('${system.id.name} 用票据换令牌失败：'
          'HTTP ${exchanged.statusCode}，返回的不是 JSON 对象：$body');
    }
    if ('${body['code']}' != '200') {
      // 服务端好好回了话、说了不给的原因，就是这个账号被拒（实测校友身份：
      // 「用户(…)已被禁用」）。没说原因的才是没见过的情况。
      final reason = body['message'];
      if (reason is String && reason.isNotEmpty) {
        throw AccessDenied(system, reason);
      }
      throw StateError('${system.id.name} 用票据换令牌失败：'
          'HTTP ${exchanged.statusCode}，code=${body['code']}');
    }

    final token = ((body['data'] as Map?)?['token'] as Map?)?['access_token'];
    if (token is! String || token.isEmpty) {
      throw StateError(
          '${system.id.name} 换票成功但 data.token.access_token 是 $token');
    }
    return token;
  }

  /// 跑一遍握手，换回会话令牌。
  ///
  /// 两步之间的那个一次性票据只在回跳地址的查询串里出现，页面加载完就没了，因此
  /// 必须逐跳跟随、在链条终点取。取不到票据分两种情况，处理方式完全不同，不能合
  /// 并：链条停在认证方的登录页说明用户没登录，要唤起登录；停在别处则是这套流程
  /// 本身变了，直接抛出——那种情况下静默重试只会把原因藏起来。
  Future<String> _handshake(
    RemoteSystem system,
    HandshakeTokenTransport transport,
  ) async {
    final (terminal, response) = await http.trace(transport.entry);

    final ticket = terminal.queryParameters[transport.ticketParam];
    if (ticket == null || ticket.isEmpty) {
      if (transport.stalledAtLogin(terminal, response)) {
        throw SessionExpired(system, transport.entry, terminal, response);
      }
      throw StateError('${system.id.name} 的握手停在 $terminal，'
          '没有带回 ${transport.ticketParam}——回跳流程可能已经变了');
    }

    // 换令牌是 GET，票据挂在查询串上。
    //
    // 实测过：同一个地址发 POST——不论 JSON 体、表单体还是把票据放在查询串
    // ——服务端一律返回一张 FreeMarker 的错误页（模板本身还缺失），dio 那头看到
    // 的是「接收数据时连接被关闭」，跟鉴权毫无关系。前端包里那个 `fetchPost`
    // 封装容易让人以为这一步是 POST，它不是。
    final (_, exchanged) = await http.trace(
      transport.exchange.replace(queryParameters: {
        transport.ticketParam: ticket,
      }),
    );
    final body = exchanged.data;
    if (body is! Map) {
      throw StateError('${system.id.name} 用票据换令牌失败：'
          'HTTP ${exchanged.statusCode}，返回的不是 JSON 对象：$body');
    }
    if (body['status'] != true) {
      // 与 [_oauthHandshake] 同理：说了原因就是这个账号被拒。图书馆预约对校友身份
      // 回的就是这里（实测「用户(…)已被禁用」）。
      final reason = body['message'];
      if (reason is String && reason.isNotEmpty) {
        throw AccessDenied(system, reason);
      }
      throw StateError('${system.id.name} 用票据换令牌失败：'
          'HTTP ${exchanged.statusCode}，status=${body['status']}');
    }

    final token = (body['data'] as Map?)?['token'];
    if (token is! String || token.isEmpty) {
      throw StateError('${system.id.name} 换票成功但 data.token 是 $token');
    }
    return token;
  }

  /// 认证方的登录页：CAS 的，或微人大的。无头 WebView 停在这里就是没登录。
  static bool atLoginPage(Uri page) =>
      (page.host == 'cas.ruc.edu.cn' && page.path == '/cas/login') ||
      (page.host == 'v.ruc.edu.cn' && page.path == '/account/login');
}
