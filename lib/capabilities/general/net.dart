/// net.fetch：迷你应用的 fetch 背后真正发请求的那一端。
///
/// 应用只能访问在 app.json 里声明过的域名，声明有两种：
///
/// - `net:<主机>`：匿名访问，`*.example.com` 匹配它的所有子域名（不含 example.com 本身）。
/// - `school:<主机>`：以用户的身份访问学校系统，只能是 `*.ruc.edu.cn` 下的具体主机。链条
///   途经统一身份认证（CAS）、微人大时由 App 用已有的登录代走；校外被 WebVPN 网关拦下时
///   先登录网关再重发，应用看不到网关。登录入口不是 302 跳转的系统，应用可以自己从统一
///   认证起头（见 [casLoginService]）。
///
/// **每个应用一个 Cookie 罐。**应用在各系统的会话存在自己的罐子里，与 App 和别的应用
/// 都分开；只有认证方（CAS、微人大、WebVPN 网关）的凭据用 App 那一份：应用拿着它去
/// 换自己的会话，但读不到它——响应里的 Set-Cookie 不交给应用，应用也设不了 Cookie 头。
///
/// **跳转过去的与直接访问的一样要用户允许。**一开始的地址由注册表核对，之后每跳到一个
/// 学校系统，先核对过它的权限再发请求（见 [_HopPermits]）。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../../auth/session_cipher.dart';
import '../../auth/session_store.dart' show LatestValueJar;
import '../../auth/topology.dart';
import '../../net/credential_scope.dart';
import '../../net/http_client.dart' hide OffCampusBlocked;
import '../../net/request_log.dart';
import '../../net/traffic.dart';
import '../../net/webvpn.dart';
import '../capability.dart';
import '../permissions.dart';

/// 应用在 app.json 的 scopes 里声明的网络访问。
class NetDeclarations {
  NetDeclarations._(this._anonymous, this._school);

  factory NetDeclarations.of(Iterable<String> scopes) {
    final anonymous = <String>{}, school = <String>{};
    for (final s in scopes) {
      if (s.startsWith(netPrefix)) anonymous.add(s.substring(netPrefix.length).toLowerCase());
      if (s.startsWith(schoolPrefix)) school.add(s.substring(schoolPrefix.length).toLowerCase());
    }
    return NetDeclarations._(anonymous, school);
  }

  static const netPrefix = 'net:';
  static const schoolPrefix = 'school:';

  final Set<String> _anonymous;
  final Set<String> _school;

  bool get isEmpty => _anonymous.isEmpty && _school.isEmpty;

  /// 以用户身份访问这个主机。
  bool school(String host) => _school.contains(host.toLowerCase());

  /// 能访问这个主机（匿名或以身份）。
  bool allows(String host) {
    final h = host.toLowerCase();
    if (_school.contains(h) || _anonymous.contains(h)) return true;
    for (final pattern in _anonymous) {
      if (pattern.startsWith('*.') && h.endsWith(pattern.substring(1))) return true;
    }
    return false;
  }

  String get key => [..._anonymous.map((h) => 'n$h'), ..._school.map((h) => 's$h')].join(' ');

  /// 声明写得对不对，不对时给一句原因。建应用时检查 app.json 用。
  static String? problem(String scope) {
    if (scope.startsWith(netPrefix)) {
      final host = scope.substring(netPrefix.length);
      final bare = host.startsWith('*.') ? host.substring(2) : host;
      if (!_hostPattern.hasMatch(bare) || !bare.contains('.')) {
        return '$scope：net: 后面只写主机名，如 net:api.example.com 或 net:*.example.com，不带 https://、端口和路径';
      }
      if (isIdentityHost(bare) || (host.startsWith('*.') && 'ruc.edu.cn'.endsWith(bare))) {
        return '$scope：统一身份认证、微人大、WebVPN 这几个登录用的地址不能直接访问';
      }
      return null;
    }
    if (scope.startsWith(schoolPrefix)) {
      final host = scope.substring(schoolPrefix.length);
      if (!_hostPattern.hasMatch(host) || !host.endsWith('.ruc.edu.cn')) {
        return '$scope：school: 只能写学校的具体主机，如 school:jw.ruc.edu.cn，不能用 *';
      }
      if (isIdentityHost(host)) {
        return '$scope：登录用的地址不用声明，访问学校系统时 App 会自己代走登录';
      }
      return null;
    }
    return null;
  }

  static final _hostPattern = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$');
}

/// 应用自己发起的统一认证登录 `https://cas.ruc.edu.cn/cas/login?service=…`：交回要跳回的地址。
/// 只认这一个地址、只带 service 一个参数；别的（登出、改密码、带别的参数的）为空。
///
/// 有的系统登录入口是一段网页脚本跳去统一认证，接口没登录时只回 401、不跳转，App 代走
/// 登录的那条 302 链条起不了头。放开这一个地址，应用就能自己起头：App 用用户的登录走完，
/// 带着一次性票据跳回 service，之后拿票据换令牌是那个系统自己的事，由应用照网页的做法写。
/// service 必须在应用以身份声明过的主机上，所以票据只会交给它声明过的系统。
Uri? casLoginService(Uri url) {
  if (url.scheme != 'https' || url.host.toLowerCase() != 'cas.ruc.edu.cn' || url.path != '/cas/login') return null;
  final params = url.queryParametersAll;
  if (params.keys.length != 1 || params['service']?.length != 1) return null;
  final service = Uri.tryParse(params['service']!.single);
  if (service == null || !(service.isScheme('https') || service.isScheme('http')) || service.host.isEmpty) return null;
  return service;
}

/// 校园卡系统里付款、改密码、绑银行卡的地址。这几件事对任何使用方都不开放（见
/// [Consequence.forbidden]），应用自己写请求也一样：有的接口不要密码，发出去就成交了。
/// 地址与 systems/smartcard/smartcard_repository.dart 里的一致，都是小写。
const forbiddenCardPaths = {
  'elepay/createprethirdtrade', 'elepay/consumefromykttoele', //
  'netpay/createprethirdtrade', 'netpay/consumefromykttonet',
  'scan/scanningconsume', 'scan/scanningresult',
  'virtualcard/qrcodepwdmodify',
  'bankcard/addbankcard', 'bankcard/rechargecard',
};

/// [url] 是不是上面那几个地址之一。大小写、多余的斜杠、`;` 后面的路径参数不影响服务器认
/// 地址，这里也不看。
bool isForbiddenCardUrl(Uri url) =>
    url.host.toLowerCase() == 'smartcard.ruc.edu.cn' &&
    forbiddenCardPaths.contains([
      for (final s in url.pathSegments)
        if (s.split(';').first.toLowerCase() case final part when part.isNotEmpty) part,
    ].join('/'));

/// App 的登录：Cookie 罐与 User-Agent。用到学校系统时才取。
typedef SchoolSession = ({CookieJar jar, String userAgent});

/// 一次 fetch 途中去过哪些要用户允许的学校系统。同一个系统只核对一次，登录来回跳的不重复问。
class _HopPermits {
  _HopPermits(this._caller, Uri start) {
    if (_need(start) case final need?) _granted.add(need.key);
  }

  final CapabilityCaller _caller;

  /// 已经允许的。起点在调用 net.fetch 时核对过。
  final _granted = <String>{};

  PermissionNeed? _need(Uri url) => permissionNeed('net.fetch', {'url': '$url'}, _caller.scopes);

  /// 要跳到 [next]：没问过的问，不允许的抛出，请求不会发出去。
  Future<void> check(Uri next) async {
    final caller = _caller;
    final need = _need(next);
    if (need == null || caller is! PermissionHolder || _granted.contains(need.key)) return;
    if (!await caller.permit(need)) {
      throw CapabilityError(CapabilityError.notPermitted, '未允许访问 ${need.target}', need.key);
    }
    _granted.add(need.key);
  }
}

/// 一个应用访问学校网站的快慢：同时最多 [atOnce] 个；攒着的 [burst] 次用完以后，每隔
/// [every] 才放一次，要等的排队，排到 [patience] 以后的不收。
///
/// 应用里一个写错的循环，会从每个装了它的人那里一直打到学校服务器上。平常取数碰不到这个数。
class NetPace {
  const NetPace({
    this.burst = 60,
    this.every = const Duration(seconds: 2),
    this.atOnce = 6,
    this.patience = const Duration(seconds: 20),
  });

  final int burst;
  final Duration every;
  final int atOnce;
  final Duration patience;
}

class _Pacer {
  _Pacer(this.pace);

  final NetPace pace;

  /// 攒着的次数都攒满是什么时候。每发一次往后推一个 [NetPace.every]。
  DateTime _full = DateTime.fromMillisecondsSinceEpoch(0);
  int _open = 0;
  final _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() job) async {
    final now = DateTime.now();
    final from = _full.isAfter(now) ? _full : now;
    final wait = from.difference(now) - pace.every * (pace.burst - 1);
    if (wait > pace.patience) {
      throw CapabilityError(
        CapabilityError.limited,
        '访问学校网站太频繁：连着最多 ${pace.burst} 次，之后每 ${pace.every.inSeconds} 秒 1 次。少取几次，或者隔久一点再取',
      );
    }
    _full = from.add(pace.every);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    if (_open < pace.atOnce) {
      _open++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      return await job();
    } finally {
      _waiting.isEmpty ? _open-- : _waiting.removeFirst().complete();
    }
  }
}

class NetFetcher {
  NetFetcher({
    required this._root,
    required this._school,
    required this._userAgent,
    this._adapter,
    this._pace = const NetPace(),
    Future<CookieJar> Function(String caller)? appJar,
  }) : _appJarOverride = appJar;

  final Future<Directory> Function() _root;
  final Future<SchoolSession> Function() _school;
  final Future<String?> Function() _userAgent;
  final HttpClientAdapter? _adapter;
  final NetPace _pace;

  /// 应用 → 它访问学校网站的快慢。
  final _pacers = <String, _Pacer>{};
  final Future<CookieJar> Function(String caller)? _appJarOverride;

  /// 与浏览器一致。
  static const maxHops = 20;

  /// 请求体、响应体各最多多大。
  static const maxBytes = 10 * 1024 * 1024;

  static const _fallbackUserAgent =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  /// 应用设了也不发的请求头。Cookie 归罐子管；User-Agent 与 App 登录时的保持一致；
  /// 其余是连接层的事，由 HTTP 库自己写。
  static const _forbidden = {
    'cookie', 'cookie2', 'host', 'content-length', 'connection', 'keep-alive', 'transfer-encoding', 'te',
    'trailer', 'upgrade', 'expect', 'user-agent', 'accept-encoding', 'via', 'date',
  };

  /// 不交给应用的响应头。
  static const _hiddenResponse = {'set-cookie', 'set-cookie2'};

  final _clients = <String, _AppClient>{};

  /// 同一个应用、同一站点同一时刻只走一条登录链，理由见 RucHttp._follow。
  final _chains = <String, Future<void>>{};

  /// 被 WebVPN 拦下过的主机：只有它们的请求带网关的凭证，见 [sendableCookies]。
  final _gated = <String>{};

  /// 网关登录，并发的请求共用一次。
  Future<void>? _gatewaySignIn;

  Future<Map<String, Object?>> fetch(CapabilityCaller caller, Map<String, Object?> args) async {
    final declared = NetDeclarations.of(caller.scopes);
    final url = Uri.tryParse(args.need<String>('url'));
    if (url == null || !(url.isScheme('http') || url.isScheme('https')) || url.host.isEmpty) {
      throw CapabilityError(CapabilityError.invalid, '只能请求 http 或 https 地址：${args['url']}');
    }
    final method = (args.maybe<String>('method') ?? 'GET').toUpperCase();
    final redirect = args.maybe<String>('redirect') ?? 'follow';
    if (redirect != 'follow' && redirect != 'manual' && redirect != 'error') {
      throw CapabilityError(CapabilityError.invalid, 'redirect 只能是 follow、manual、error');
    }
    final headers = <String, String>{};
    for (final pair in args.maybe<List<Object?>>('headers') ?? const []) {
      if (pair case [final String name, final String value]) {
        final key = name.toLowerCase();
        if (_forbidden.contains(key) || key.startsWith('proxy-') || key.startsWith('sec-')) continue;
        headers[key] = headers.containsKey(key) ? '${headers[key]}, $value' : value;
      }
    }
    final body = switch (args['body']) {
      null => null,
      final String b64 => base64Decode(b64),
      _ => throw const CapabilityError(CapabilityError.invalid, 'body 要是 base64 文本'),
    };
    if (body != null && body.length > maxBytes) {
      throw const CapabilityError(CapabilityError.limited, '请求体超过 10 MB');
    }

    if (isIdentityHost(url.host)) {
      // 唯一放开的：从统一认证登录到应用声明过的学校系统（系统的登录入口是网页脚本跳过去的）。
      final service = casLoginService(url);
      if (method != 'GET' || service == null || !declared.school(service.host)) {
        throw CapabilityError(
          CapabilityError.denied,
          '${url.host} 是登录用的地址，应用不能直接访问；访问学校系统时 App 会自己代走登录。'
          '系统的接口没登录时不跳转（回 401 之类）的，GET https://cas.ruc.edu.cn/cas/login?service=<回调地址>，'
          '回调地址要在 school: 声明过的主机上',
        );
      }
    }
    if (!declared.allows(url.host) && !isIdentityHost(url.host)) {
      throw CapabilityError(CapabilityError.denied, '没有在 app.json 里声明 ${url.host}（net:${url.host} 或 school:${url.host}）');
    }

    final client = await _clientFor(caller.id, declared);
    final request = _Request(url, method, headers, body);
    try {
      Future<(Uri, Response<ResponseBody>, Uint8List, int)> run() =>
          _run(client, declared, request, redirect, caller.id, _HopPermits(caller, url));
      final (terminal, response, bytes, hops) = url.host.toLowerCase().endsWith('.ruc.edu.cn')
          ? await (_pacers[caller.id] ??= _Pacer(_pace)).run(run)
          : await run();
      return _result(terminal, response, bytes, hops > 0);
    } on CapabilityError {
      rethrow;
    } on SecondFactorRequired catch (e) {
      throw CapabilityError(CapabilityError.needsVerification, '统一身份认证要先做二次验证：$e');
    } on SessionExpired catch (e) {
      throw CapabilityError(CapabilityError.notSignedIn, '$e');
    } on OffCampusBlocked catch (e) {
      throw CapabilityError(CapabilityError.network, '$e');
    } on DioException catch (e) {
      throw CapabilityError(CapabilityError.network, connectFailure(e));
    } on SocketException catch (e) {
      throw CapabilityError(CapabilityError.network, e.message);
    } on HttpException catch (e) {
      throw CapabilityError(CapabilityError.network, e.message);
    } on TimeoutException {
      throw const CapabilityError(CapabilityError.network, '连接超时');
    }
  }

  /// 走完一次请求：跟随跳转、代走登录，返回终点地址、响应、响应体与跳了几次。
  Future<(Uri, Response<ResponseBody>, Uint8List, int)> _run(
    _AppClient client,
    NetDeclarations declared,
    _Request original,
    String redirect,
    String caller,
    _HopPermits permits, {
    bool resent = false,
    bool waited = false,
  }) async {
    var request = original;
    // 从统一认证起头的（见 [casLoginService]）也是以身份走。
    var identity = declared.school(original.url.host) || isIdentityHost(original.url.host);
    var referer = original.headers['referer'];
    var hops = 0;
    // 非 GET 请求被送去登录时：先沿 GET 把会话领回来，再把原请求重发一次（与 RucHttp.postForm 同理）。
    var resendAfterLogin = false;
    Completer<void>? chain;
    final chainKey = '$caller ${original.url.origin}';
    try {
      while (true) {
        Response<ResponseBody> response;
        try {
          response = await _send(client, declared, request, referer, identity);
        } on OffCampusBlocked {
          // 凭证不走明文：换成 https 再发，https 也连不上就是只能在校园网里访问。
          final plain = request.url;
          request = request.at(toHttps(plain));
          try {
            response = await _send(client, declared, request, referer, identity);
          } on DioException {
            throw OffCampusBlocked(plain);
          }
        }
        final status = response.statusCode ?? 0;
        final location = response.headers.value('location');
        if (status < 300 || status >= 400 || location == null) {
          final bytes = await _read(response);
          if (identity) _checkLoginPage(request.url, original.url, response, bytes);
          if (resendAfterLogin && !resent) {
            return await _run(client, declared, original, redirect, caller, permits, resent: true, waited: true);
          }
          return (request.url, response, bytes, hops);
        }

        final next = _keepHttps(request.url, request.url.resolve(location));
        final intoLogin = identity && isIdentityHost(next.host) && !isIdentityHost(request.url.host);

        // 登录链开始了：同一站点已有一条在走就等它走完再从头来。
        if (intoLogin && chain == null && !waited) {
          final running = _chains[chainKey];
          if (running != null) {
            await _drain(response);
            await running;
            return await _run(client, declared, original, redirect, caller, permits, resent: resent, waited: true);
          }
          chain = Completer<void>();
          _chains[chainKey] = chain.future;
        }

        final inLogin = isIdentityHost(request.url.host) || intoLogin;
        if (!inLogin) {
          if (redirect == 'manual' || redirect == 'error') {
            final bytes = await _read(response);
            return (request.url, response, bytes, hops);
          }
        }
        await _drain(response);

        if (++hops > maxHops) {
          throw CapabilityError(CapabilityError.schoolError, '${original.url} 的重定向超过 $maxHops 跳，疑似循环');
        }
        if (!(declared.allows(next.host) || (identity && isIdentityHost(next.host)))) {
          throw CapabilityError(CapabilityError.denied, '${request.url.host} 跳到了没有声明的 ${next.host}（${next.scheme}://${next.host}${next.path}）');
        }
        await permits.check(next);
        if (declared.school(next.host)) identity = true;

        if (intoLogin && request.method != 'GET' && request.method != 'HEAD') resendAfterLogin = true;
        final keepMethod = status == 307 || status == 308;
        final toGet = request.method != 'GET' && request.method != 'HEAD' &&
            (resendAfterLogin || status == 303 || (!keepMethod && request.method == 'POST'));
        referer = request.url.toString();
        request = request.redirected(
          next,
          toGet: toGet,
          crossOrigin: next.origin != request.url.origin,
        );
      }
    } finally {
      if (chain != null) {
        unawaited(_chains.remove(chainKey));
        chain.complete();
      }
    }
  }

  /// 链条停在认证方的登录页：用户在 App 里没登录、登录失效，或要先做二次验证。
  static void _checkLoginPage(Uri terminal, Uri url, Response<ResponseBody> response, Uint8List bytes) {
    if (casLoginPage(terminal, null)) {
      final text = utf8.decode(bytes, allowMalformed: true);
      if (text.contains('name="_eventId" value="doubleSubmit"')) {
        throw CapabilityError(CapabilityError.needsVerification, '统一身份认证要先做二次验证（$url）');
      }
      throw CapabilityError(CapabilityError.notSignedIn, '统一身份认证没有登录或已失效（$url）');
    }
    if (tiupLoginPage(terminal, null)) {
      throw CapabilityError(CapabilityError.notSignedIn, '微人大没有登录或已失效（$url）');
    }
  }

  /// 发一跳。校外被 WebVPN 网关拦下时，以身份访问的先登录网关再重发一次。
  Future<Response<ResponseBody>> _send(
      _AppClient client, NetDeclarations declared, _Request request, String? referer, bool identity) async {
    // 每一跳都查：跳转过去的也算。
    if (isForbiddenCardUrl(request.url)) {
      throw const CapabilityError(
        CapabilityError.denied,
        '付款、改密码、绑银行卡不对应用开放。用 openPage 打开 RUCGo 的校园卡、电费或网费页，由用户自己办',
      );
    }
    Future<Response<ResponseBody>> once() => client.dio.requestUri<ResponseBody>(
          request.url,
          data: request.body == null ? null : Stream.value(request.body!),
          options: Options(
            method: request.method,
            responseType: ResponseType.stream,
            headers: {
              'Accept-Language': 'zh-CN,zh;q=0.9',
              ...request.headers,
              if (referer != null && !request.headers.containsKey('referer')) 'Referer': referer,
              if (request.body != null) Headers.contentLengthHeader: request.body!.length,
            },
          ),
        );
    final response = await once();
    if (!_stoppedByGateway(response)) return response;
    await _drain(response);
    if (!identity && !declared.school(request.url.host)) {
      throw CapabilityError(CapabilityError.denied,
          '${request.url.host} 在校外要先登录 WebVPN 才能访问；以你的身份访问要在 app.json 里声明 school:${request.url.host}');
    }
    if (request.url.scheme != 'https') throw OffCampusBlocked(request.url);
    final session = await _school();
    if (_gated.add(request.url.host.toLowerCase())) {
      final names = {for (final c in await session.jar.loadForRequest(WebVpn.signIn)) c.name};
      if (names.containsAll(WebVpn.cookieNames)) {
        final again = await once();
        if (!_stoppedByGateway(again)) return again;
        await _drain(again);
      }
    }
    await (_gatewaySignIn ??= RucHttp(jar: session.jar, userAgent: session.userAgent, adapter: _adapter)
        .signInGateway()
        .whenComplete(() => _gatewaySignIn = null));
    final retried = await once();
    if (_stoppedByGateway(retried)) {
      await _drain(retried);
      throw CapabilityError(CapabilityError.schoolError, '已登录 WebVPN，${request.url.host} 仍被网关拦下');
    }
    return retried;
  }

  static bool _stoppedByGateway(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    final location = response.headers.value('location');
    return status >= 300 && status < 400 &&
        location != null &&
        WebVpn.isLoginPage(response.requestOptions.uri.resolve(location));
  }

  static Future<Uint8List> _read(Response<ResponseBody> response) async {
    final stream = response.data?.stream;
    if (stream == null) return Uint8List(0);
    final out = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      out.add(chunk);
      if (out.length > maxBytes) {
        throw const CapabilityError(CapabilityError.limited, '响应超过 10 MB');
      }
    }
    return out.takeBytes();
  }

  static Future<void> _drain(Response<ResponseBody> response) async {
    try {
      await response.data?.stream.drain<void>();
    } catch (_) {}
  }

  static Map<String, Object?> _result(Uri url, Response<ResponseBody> response, Uint8List bytes, bool redirected) {
    final headers = <List<String>>[];
    response.headers.forEach((name, values) {
      if (_hiddenResponse.contains(name.toLowerCase())) return;
      for (final v in values) {
        headers.add([name.toLowerCase(), v]);
      }
    });
    String? text;
    try {
      // 合法的 UTF-8 直接交文本，JS 那边不用再解码 base64。
      text = const Utf8Decoder(allowMalformed: false).convert(bytes);
    } on FormatException {
      text = null;
    }
    return {
      'status': response.statusCode,
      'statusText': response.statusMessage ?? '',
      'headers': headers,
      'url': url.toString(),
      'redirected': redirected,
      if (text != null) 'text': text else 'base64': base64Encode(bytes),
    };
  }

  static Uri _keepHttps(Uri from, Uri to) =>
      from.scheme == 'https' && to.scheme == 'http' && to.host == from.host
          ? to.replace(scheme: 'https', port: to.hasPort && to.port != 80 ? to.port : null)
          : to;

  Future<_AppClient> _clientFor(String caller, NetDeclarations declared) async {
    final existing = _clients[caller];
    if (existing != null && existing.key == declared.key) return existing;
    final own = await (_appJarOverride?.call(caller) ?? _openAppJar(caller));
    final userAgent = await _userAgent() ?? _fallbackUserAgent;
    final jar = _LayeredJar(own, declared, () async => (await _school()).jar, _gated);
    final dio = Dio(BaseOptions(
      followRedirects: false,
      validateStatus: (_) => true,
      headers: {'User-Agent': userAgent},
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ));
    dio.interceptors
      ..add(RequestLogInterceptor(requestLog))
      ..add(CookieManager(jar));
    dio.httpClientAdapter = _adapter ?? MeteredAdapter(TrafficUse.web);
    return _clients[caller] = _AppClient(dio, declared.key);
  }

  Future<CookieJar> _openAppJar(String caller) async {
    final safe = caller.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    final dir = Directory('${(await _root()).path}/$safe/cookies');
    await dir.create(recursive: true);
    return LatestValueJar(PersistCookieJar(persistSession: true, storage: SealedCookieStorage(dir.path)));
  }
}

class _AppClient {
  _AppClient(this.dio, this.key);
  final Dio dio;
  final String key;
}

class _Request {
  _Request(this.url, this.method, this.headers, this.body);

  final Uri url;
  final String method;
  final Map<String, String> headers;
  final Uint8List? body;

  _Request at(Uri url) => _Request(url, method, headers, body);

  /// 跳到 [next]：303 与 POST 的 301/302 改成 GET、丢掉请求体；跨站去掉 Authorization。
  _Request redirected(Uri next, {required bool toGet, required bool crossOrigin}) {
    final h = Map.of(headers);
    if (toGet) {
      h.remove('content-type');
      h.remove('content-encoding');
      h.remove('content-language');
      h.remove('content-location');
    }
    if (crossOrigin) h.remove('authorization');
    return _Request(next, toGet ? 'GET' : method, h, toGet ? null : body);
  }
}

/// 应用的 Cookie 罐，叠在 App 的上面：认证方的 Cookie 读写 App 那一份，WebVPN 网关的凭据
/// （作用于整个 ruc.edu.cn）在以身份访问的学校系统上也用 App 那一份，其余都是应用自己的。
class _LayeredJar implements CookieJar {
  _LayeredJar(this._own, this._declared, this._shared, this._gated);

  final CookieJar _own;
  final NetDeclarations _declared;
  final Future<CookieJar> Function() _shared;
  final Set<String> _gated;

  @override
  bool get ignoreExpires => false;

  bool _gatewayCredentials(Uri uri) => _declared.school(uri.host);

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async => sendableCookies(uri, await _load(uri), _gated);

  Future<List<Cookie>> _load(Uri uri) async {
    if (isIdentityHost(uri.host)) return (await _shared()).loadForRequest(uri);
    final own = await _own.loadForRequest(uri);
    if (!_gatewayCredentials(uri)) return own;
    final gateway = (await (await _shared()).loadForRequest(uri)).where((c) => WebVpn.cookieNames.contains(c.name));
    return [...own.where((c) => !WebVpn.cookieNames.contains(c.name)), ...gateway];
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) async {
    if (cookies.isEmpty) return;
    if (isIdentityHost(uri.host)) return (await _shared()).saveFromResponse(uri, cookies);
    if (!_gatewayCredentials(uri)) return _own.saveFromResponse(uri, cookies);
    final gateway = cookies.where((c) => WebVpn.cookieNames.contains(c.name)).toList();
    final own = cookies.where((c) => !WebVpn.cookieNames.contains(c.name)).toList();
    if (gateway.isNotEmpty) await (await _shared()).saveFromResponse(uri, gateway);
    if (own.isNotEmpty) await _own.saveFromResponse(uri, own);
  }

  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) => _own.delete(uri, withDomainSharedCookie);

  @override
  Future<void> deleteAll() => _own.deleteAll();
}

List<Capability> netCapabilities(NetFetcher fetcher) => [
      Capability(
        name: 'net.fetch',
        version: 1,
        // 传输层本身：会不会改东西取决于应用发的是什么。能访问哪些地址在安装时由用户
        // 看过声明（app.json 的 net:、school:），每次请求不再确认。
        consequence: Consequence.read,
        scope: '',
        description: '发一个 HTTP 请求（应用里用全局的 fetch，不直接调这个）。只能访问 app.json 里声明的 net:、school: 主机。',
        run: fetcher.fetch,
      ),
    ];
