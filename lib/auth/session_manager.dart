import 'dart:io' as io;

import 'package:dio/dio.dart';

import '../net/http_client.dart';
import 'credentials.dart';
import 'request_signing.dart';
import 'session_store.dart';
import 'token_vault.dart';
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
    TokenVault? tokens,
    this.walkWeb = walkInWebView,
  }) : tokens = tokens ?? MemoryTokenVault();

  /// 让 WebView 走一遍某个入口的办法，默认即 [walkInWebView]。见 [_rescue]。
  final WebWalker walkWeb;

  final SessionStore store;
  final RucHttp http;

  /// 能不能碰 WebView：从它那里重采登录态、读它的本地存储。后台取数时为 false——
  /// 后台没有界面，WebView 能否在那里起来也没有验证过。那时会话失效就直接抛
  /// [SessionExpired]，凭据在本地存储里的系统（本科教务）根本取不了。
  final bool webView;

  /// 从 WebView 本地存储取凭据的办法，默认即 [readWebStorage]。测试换掉它，
  /// 不必起 WebView。
  final StorageReader readStorage;

  /// 从本地存储读到的凭据留一份在这里，见 [TokenVault]。
  final TokenVault tokens;

  /// 已解析出的凭据请求头，按系统缓存。凭据失效时清掉，下次重新读取。
  final _headers = <SystemId, Map<String, String>>{};

  /// 服务端拒掉过的本地存储凭据，按系统记下。重新读取时跳过它，见
  /// [readWebStorage] 的 `rejected`。
  final _rejected = <SystemId, String>{};

  /// 已预置过 Cookie 的系统。
  final _seeded = <SystemId>{};

  /// 正在取的凭据，按系统。并发的请求共用同一次，见 [_headersFor]。
  final _pending = <SystemId, Future<Map<String, String>>>{};

  /// 每次 [forgetCredentials] 加一。取凭据途中换了身份，取回来的是上一个人的，不能
  /// 存下。
  var _generation = 0;

  Future<Response<dynamic>> get(
    RemoteSystem system,
    Uri url, {
    List<String>? hops,
    bool refresh = true,
  }) async {
    await _seed(system);
    return _refreshOnce(system, refresh: refresh, (credential) async {
      final signed = system.signer?.call(url, null);
      return http.fetch(
        signed?.url ?? url,
        system,
        headers: {...system.headers, ...credential, ...?signed?.headers},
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
    return http.fetch(signed?.url ?? url, system, headers: {...system.headers, ...?signed?.headers});
  }

  /// 同 [getPublic]，参数放在 JSON 体里（图书馆的检索与馆藏）。
  Future<Response<dynamic>> postPublic(RemoteSystem system, Uri url, Object body) {
    final signed = _signBody(system, url, body);
    return http.postJson(signed?.url ?? url, signed?.body ?? body, system,
        headers: {...system.headers, ...?signed?.headers});
  }

  /// 同 [get]，但参数放在 JSON 体里。
  Future<Response<dynamic>> post(RemoteSystem system, Uri url, Object body) => _post(system, url, body);

  Future<Response<dynamic>> _post(
    RemoteSystem system,
    Uri url,
    Object body, {
    bool refresh = true,
  }) async {
    await _seed(system);
    return _refreshOnce(system, refresh: refresh, (credential) async {
      final signed = _signBody(system, url, body);
      return http.postJson(
        signed?.url ?? url,
        signed?.body ?? body,
        system,
        headers: {...system.headers, ...credential, ...?signed?.headers},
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
    return _refreshOnce(system, (credential) async {
      return http.postForm(url, fields, system, headers: {...system.headers, ...credential});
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
    return _refreshOnce(system, (credential) async {
      return http.postMultipart(url, body, system, headers: {...system.headers, ...credential});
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
    Future<T> Function(Map<String, String> credential) send, {
    bool credential = true,
    bool refresh = true,
  }) async {
    // 令牌要靠 WebView 走一遍才拿到的系统：刚走过、停在了登录页，再走一遍还是那样。
    var walkedToLogin = false;
    Future<T> attempt() async {
      final Map<String, String> used;
      try {
        used = credential ? await _headersFor(system) : const {};
      } on SessionExpired {
        walkedToLogin = system.credential is LandingTokenTransport;
        rethrow;
      }
      try {
        return await send(used);
      } on SessionExpired catch (expired) {
        await _forgetRejected(system, used, expired);
        rethrow;
      }
    }

    if (!webView || !refresh) return attempt();

    try {
      return await attempt();
    } on SessionExpired catch (expired) {
      if (walkedToLogin) rethrow;
      // 采集的是**失效的那一方**，不一定是本系统的认证方：微人大在校外先要过
      // WebVPN 网关，网关靠的是 CAS。只采微人大的，CAS 那份旧会话补不回来。
      await _harvest(expired.provider);
    }

    // 重试用的凭据若同样被拒，[attempt] 里一样作废，不会留在缓存里等下一次请求拿去用。
    try {
      return await attempt();
    } on SessionExpired catch (expired) {
      if (!refresh || !await _rescue(expired.system)) rethrow;
    }
    return attempt();
  }

  /// 登录页正停在统一身份认证的登录表单上，由登录页自己设。这时不让无头 WebView
  /// 去走入口：它会打开同一个登录页、领一份新的会话 Cookie，两个 WebView 共用 Cookie，
  /// 用户正在填的那张表单就对不上了。
  bool loginFormOpen = false;

  /// 正在从 WebView 采集 Cookie 的认证方：并发请求同时失效时共用同一趟采集。
  final _harvesting = <ProviderId, Future<int>>{};

  Future<int> _harvest(IdentityProvider provider) {
    final running = _harvesting[provider.id];
    if (running != null) return running;
    late final Future<int> job;
    job = store.harvest(provider.cookieOrigins).whenComplete(() {
      if (identical(_harvesting[provider.id], job)) _harvesting.remove(provider.id);
    });
    return _harvesting[provider.id] = job;
  }

  /// 正在进行的 [_rescue]，按系统。并发的请求共用一次。
  final _rescues = <SystemId, Future<bool>>{};

  /// 原生这边换不来会话时，让 WebView 自己走一遍这个系统的入口，把结果拿过来。
  ///
  /// **为什么还有这一步。**[_refreshOnce] 的头一次重试只是把 WebView 里的 CAS 登录态
  /// 搬过来，再由原生自己去换票。可是 CAS 对原生发起的换票有时并不放行，而同一时刻
  /// WebView 里明明登着：2026-12-01 内测，「我的预约」磁贴说需要登录，点进去数智人大
  /// 网页里显示着姓名，登录页却一直说「尚未登录」。原生链停在哪里看不到，但 WebView
  /// 是登录态的正本，让它替原生走这一趟最稳：
  ///
  /// - 握手换令牌的系统（空间预约、场馆）：WebView 带回一次性票据的那一跳被拦下、
  ///   不让页面自己用掉，票据交给原生去换令牌。
  /// - Cookie 凭据的系统与 WebVPN 网关：WebView 走完入口链，把 CAS 与这个系统根路径
  ///   上的 Cookie 搬过来。
  ///
  /// WebView 自己也停在登录页，才是真的要用户登录，返回 false。本科教务与图书馆不走这里，
  /// 它们的凭据本来就是从 WebView 取的，见 [readWebStorage] 与 [_land]。
  Future<bool> _rescue(RemoteSystem target) {
    if (!webView || loginFormOpen || vaultedHeader(target.credential) != null) {
      return Future.value(false);
    }
    final running = _rescues[target.id];
    if (running != null) return running;
    final generation = _generation;
    late final Future<bool> rescue;
    rescue = _rescueOnce(target, generation).catchError((Object _) => false).whenComplete(() {
      if (identical(_rescues[target.id], rescue)) _rescues.remove(target.id);
    });
    return _rescues[target.id] = rescue;
  }

  Future<bool> _rescueOnce(RemoteSystem target, int generation) async {
    final transport = target.credential;
    final entry = webEntry(target);
    final ticketParam = switch (transport) {
      HandshakeTokenTransport(:final ticketParam) => ticketParam,
      OAuthTicketTransport(:final ticketParam) => ticketParam,
      _ => null,
    };
    final landed = await walkWeb(
      entry,
      intercept: ticketParam == null
          ? null
          : (page) => page.queryParameters[ticketParam]?.isNotEmpty ?? false,
      atLogin: atLoginPage,
    );
    if (landed == null || generation != _generation) return false;

    await store.harvest(target.provider.cookieOrigins);
    switch (transport) {
      case HandshakeTokenTransport():
        final token =
            await _handshakeExchange(target, transport, landed.queryParameters[ticketParam]!);
        _headers[target.id] = {transport.headerName: token};
      case OAuthTicketTransport():
        final token =
            await _oauthExchange(target, transport, landed.queryParameters[ticketParam]!);
        _headers[target.id] = {transport.headerName: token};
      case CookieTransport():
        // 只搬根路径上的：WebView 给的是不带路径的裸键值对，深路径上的同名 Cookie
        // 写到根上会盖掉别的模块那份，见 [SessionStore.harvest]。
        await store.harvest([Uri.parse('${target.cookiePaths.first.origin}/')]);
      case StorageTokenTransport() || LandingTokenTransport():
        return false;
    }
    return generation == _generation;
  }

  /// 请求被判为未登录之后，丢掉这次用的凭据。
  ///
  /// 三条规矩，每一条都对应一种「明明登着却要重新登录，或者一直转圈」：
  ///
  /// - **只认本系统自己说的不行。**校外请求先过 WebVPN 网关，网关登不上抛的
  ///   [SessionExpired] 指向网关，本科教务的凭据根本没送到教务那里。以前照样把它记
  ///   成「被拒」，重读时跳过本地存储里那个好好的值，等一个永远不会来的新值，等满
  ///   时限报错。
  /// - **只丢这次用的那一份。**并发的几个请求拿着同一个旧凭据先后失败：第一个失败
  ///   后已经重读到新凭据并缓存，第二个失败时若不看是哪一份就照删，删的是新的，还会
  ///   把新的记成被拒——之后每次重读都在等一个更新的值。
  /// - 凭据存在本地存储里的，记下被拒的那个值：本地存储里多半还是它，重读时不跳过
  ///   就又拿回来了。落盘的那份一并删掉。
  Future<void> _forgetRejected(
    RemoteSystem system,
    Map<String, String> used,
    SessionExpired expired,
  ) async {
    if (expired.system.id != system.id) return;
    if (identical(_headers[system.id], used)) _headers.remove(system.id);
    if (vaultedHeader(system.credential) case final headerName?) {
      final token = used[headerName];
      if (token == null) return;
      _rejected[system.id] = token;
      if (await tokens.read(system.id) == token) await tokens.remove(system.id);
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
      _refreshOnce(system, credential: false, (_) async {
        hops?.clear();
        final (terminal, response) =
            await http.trace(entry, hops: hops, closed: system.closedNotice);
        if (system.isUnauthenticated(terminal, response)) {
          throw sessionExpiredAt(system, entry, terminal, response);
        }
        return terminal;
      });

  /// 探测该系统的会话是否可用。
  ///
  /// [refresh] 为 false 时失效了不去 WebView 里重采、重读，直接抛：登录页自己就开着
  /// 一个 WebView，再开一个只会和它抢着换票。
  Future<Response<dynamic>> probe(RemoteSystem system,
          {List<String>? hops, bool refresh = true}) =>
      switch (system.probeBody) {
        final body? => _post(system, system.probe, body, refresh: refresh),
        null => get(system, system.probe, hops: hops, refresh: refresh),
      };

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
      case LandingTokenTransport():
        final token = await _land(system, transport);
        return '登录链终点取得令牌，长度 ${token.length}';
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
  Future<void> forgetCredentials() async {
    _generation++;
    _headers.clear();
    _rejected.clear();
    _seeded.clear();
    await tokens.clear();
  }

  /// 丢弃全部登录态与缓存的凭据。
  Future<void> clear() async {
    await forgetCredentials();
    await store.clear();
  }

  /// 服务端拒掉过的那个本地存储凭据，没有就是 null。登录页要在页面读到它之前删掉
  /// 它，见 [dropDeadTokenScript]。
  String? rejectedToken(RemoteSystem system) => _rejected[system.id];

  /// 登录页里看着用户登完、亲手从那个 WebView 读到的凭据，直接收下。
  ///
  /// 以前登录页每加载完一次就让 [probe] 去取凭据，而取凭据要另开一个无头 WebView
  /// 打开教务——用户这边的教务页面正在走 CAS 换票，那边又走一遍。两条换票链共用
  /// 一份 CAS 会话，互相覆盖，常见的结局是一边停在 CAS 的错误页，等满时限才报错，
  /// 登录页就一直停着。读用户眼前这一页的本地存储，就只有一条链。
  ///
  /// 被拒过的那个值不收，见 [readWebStorage] 的 `rejected`。
  Future<bool> adoptToken(RemoteSystem system, String token) async {
    final transport = system.credential;
    if (transport is! StorageTokenTransport) return false;
    if (token.isEmpty || token == _rejected[system.id] || jwtExpired(token)) return false;
    await store.harvest([transport.origin]);
    _headers[system.id] = {transport.headerName: token, ...transport.extraHeaders};
    await tokens.write(system.id, token);
    return true;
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

  /// 本系统要带的凭据请求头。
  ///
  /// **并发的请求共用一次读取。**课表、今天页、考试、提醒在冷启动时几乎同时要教务
  /// 的凭据；各取各的，就是同时开好几个无头 WebView 打开教务，各自去 CAS 换票。CAS
  /// 把 OAuth 回调记在同一份服务端会话里，几条链互相覆盖，有的停在 CAS 的错误页等满
  /// 时限；最后写进本地存储的凭据与 Cookie 罐里的 `SESSION` 还可能出自不同的两条
  /// 链，配不上对，服务端当作没登录。握手换令牌的系统同理。
  Future<Map<String, String>> _headersFor(RemoteSystem system) {
    final cached = _headers[system.id];
    if (cached != null) return Future.value(cached);
    final running = _pending[system.id];
    if (running != null) return running;
    final generation = _generation;
    late final Future<Map<String, String>> pending;
    pending = _resolveHeaders(system).then((headers) async {
      if (generation != _generation) {
        throw StateError('取 ${system.id.name} 凭据途中换了身份');
      }
      _headers[system.id] = headers;
      if (vaultedHeader(system.credential) case final headerName?) {
        await tokens.write(system.id, headers[headerName]!);
      }
      return headers;
    }).whenComplete(() {
      if (identical(_pending[system.id], pending)) _pending.remove(system.id);
    });
    return _pending[system.id] = pending;
  }

  /// 取一份凭据请求头。存进缓存由 [_headersFor] 统一做。
  Future<Map<String, String>> _resolveHeaders(RemoteSystem system) async {
    final transport = system.credential;
    switch (transport) {
      case CookieTransport():
        return const {};
      case StorageTokenTransport():
        // 先看落盘的那份。与它配对的 `SESSION` Cookie 在 Cookie 罐里，也落着盘。
        final saved = await tokens.read(system.id);
        if (saved != null && saved != _rejected[system.id] && !jwtExpired(saved)) {
          return {transport.headerName: saved, ...transport.extraHeaders};
        }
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
        return headers;
      case LandingTokenTransport():
        final saved = await tokens.read(system.id);
        if (saved != null && saved != _rejected[system.id] && !jwtExpired(saved)) {
          return {transport.headerName: saved};
        }
        return {transport.headerName: await _land(system, transport)};
      case HandshakeTokenTransport():
        return {transport.headerName: await _handshake(system, transport)};
      case OAuthTicketTransport():
        return {transport.headerName: await _oauthHandshake(system, transport)};
    }
  }

  /// 让 WebView 走一遍登录链，从落地页的地址里取令牌，见 [LandingTokenTransport]。
  ///
  /// 后台没有 WebView，登录页正开着时也不能走（见 [loginFormOpen]），都当作需要登录。
  Future<String> _land(RemoteSystem system, LandingTokenTransport transport) async {
    if (!webView || loginFormOpen) throw SessionExpired(system, transport.entry, transport.entry);
    // 先由原生取一下入口：WebView 只会说没走到，断网、超时要在这里照实抛出来，
    // 不能说成没登录。
    await http.trace(transport.entry);
    final landed = await walkWeb(
      transport.entry,
      intercept: (page) => transport.tokenIn(page) != null,
      atLogin: atLoginPage,
    );
    if (landed == null) throw SessionExpired(system, transport.entry, transport.entry);
    return transport.tokenIn(landed)!;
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
        throw sessionExpiredAt(system, transport.entry, terminal, response);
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
    return _oauthExchange(system, transport, ticket);
  }

  /// [_oauthHandshake] 的第二步：拿票据换令牌。
  Future<String> _oauthExchange(
    RemoteSystem system,
    OAuthTicketTransport transport,
    String ticket,
  ) async {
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
        throw sessionExpiredAt(system, transport.entry, terminal, response);
      }
      throw StateError('${system.id.name} 的握手停在 $terminal，'
          '没有带回 ${transport.ticketParam}——回跳流程可能已经变了');
    }
    return _handshakeExchange(system, transport, ticket);
  }

  /// [_handshake] 的第二步：拿票据换令牌。
  Future<String> _handshakeExchange(
    RemoteSystem system,
    HandshakeTokenTransport transport,
    String ticket,
  ) async {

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

  /// 在网页里走一遍就能替这个系统建起会话的地址：握手的系统是握手起点，其余是登录
  /// 入口，没有就是探针。
  static Uri webEntry(RemoteSystem system) => switch (system.credential) {
        HandshakeTokenTransport(:final entry) => entry,
        OAuthTicketTransport(:final entry) => entry,
        LandingTokenTransport(:final entry) => entry,
        _ => system.loginEntry ?? system.probe,
      };

  /// 认证方的登录页：CAS 的，或微人大的。无头 WebView 停在这里就是没登录。
  static bool atLoginPage(Uri page) =>
      (page.host == 'cas.ruc.edu.cn' && page.path == '/cas/login') ||
      (page.host == 'v.ruc.edu.cn' && page.path == '/account/login');
}
