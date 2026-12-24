import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../net/webvpn.dart';
import 'token_vault.dart';

/// 凭据随请求发出的方式。
///
/// 实测下来学校的系统用了四种，差别足够大，必须在类型上区分：Cookie 由 Cookie
/// 罐自动携带，什么都不用做；本科教务的凭据是一段 JWT，存在 WebView 的本地存储
/// 里、以自定义请求头发送，Cookie 罐对它完全无效；空间预约的凭据要自己跑一段
/// CAS 握手换来，谁都不会主动给；easybook 则是一段 OAuth2 授权码流程，换取那一
/// 步还得自带签名。
sealed class CredentialTransport {
  const CredentialTransport();
}

/// 凭据是 Cookie。由 Cookie 罐自动携带，无需额外处理。
class CookieTransport extends CredentialTransport {
  const CookieTransport();
}

/// 凭据是一段存在 WebView 本地存储里的字符串，取出后放进请求头。
class StorageTokenTransport extends CredentialTransport {
  const StorageTokenTransport({
    required this.origin,
    required this.storageKey,
    required this.headerName,
    this.extraHeaders = const {},
  });

  /// 到哪个站点的本地存储里去读。
  final Uri origin;

  /// 键名。
  final String storageKey;

  /// 取出的值放进哪个请求头。
  final String headerName;

  /// 与凭据同时必须携带的其他请求头。
  ///
  /// 本科教务实测：只带凭据头返回 `security.RequestHolder.app.isNull`，
  /// 必须同时带上 `app: PCWEB` 才成功。
  final Map<String, String> extraHeaders;
}

/// 凭据要自己跑一段握手换来。空间预约（`jsq-v`）属于这一种。
///
/// 它的登录是两步，不能当成一步：先请求 [entry]，那是一条普通的 CAS 链，走完
/// 会回跳到站点自己的页面，地址栏里带着一次性票据（查询参数 [ticketParam]）；
/// 再把票据 POST 给 [exchange]，才换到真正的会话令牌，之后每个请求以
/// [headerName] 头携带。
///
/// 票据只在回跳地址里出现一次，页面加载完就没了，所以必须逐跳跟随重定向、在链条
/// 终点把它取下来——这正是本客户端不用 dio 内建重定向的另一个理由。
class HandshakeTokenTransport extends CredentialTransport {
  const HandshakeTokenTransport({
    required this.entry,
    required this.exchange,
    required this.ticketParam,
    required this.headerName,
    required this.stalledAtLogin,
  });

  /// 握手的起点。请求它会被重定向到认证方，认证完再跳回来。
  final Uri entry;

  /// 握手的链条是不是停在了认证方的登录页，即用户尚未登录。
  ///
  /// **不能复用系统自己的失效判据。**那一条描述的是接口未鉴权时的样子（这里是
  /// 干净的 HTTP 401），而握手失败时根本没走到接口，链条停在认证方的登录页、状
  /// 态码是 200。两者是同一件事的两种外观，判据却完全不同。
  final bool Function(Uri terminal, dynamic response) stalledAtLogin;

  /// 拿票据换会话令牌的接口。
  final Uri exchange;

  /// 回跳地址里承载一次性票据的查询参数名。
  final String ticketParam;

  /// 会话令牌放进哪个请求头。**不带 `Bearer` 前缀**，服务端要的就是裸值。
  final String headerName;
}

/// 凭据由一段 OAuth2 授权码流程换来。easybook 属于这一种。
///
/// 与 [HandshakeTokenTransport] 形状相近但换取那一步完全不同，不能合并：那边是
/// GET、票据挂在查询串上、认证方是 CAS；这边是 **POST、票据放在请求头里**，认证
/// 方是微人大，而且**换取请求本身也要签名**——少了签名服务端只回一句「请求参数
/// 错误」，与票据过期长得一样。
///
/// 完整链条（2026-09-01 从前端包读出）：
/// 1. 请求 [entry]，302 去微人大的 `/oauth2/authorize`，认证完带着授权码跳回
///    [entry]；服务端拿授权码换到用户，再跳到自家登录页，地址栏上挂着一次性票据
///    （查询参数 [ticketParam]）。
/// 2. 把票据以 [ticketHeader] 请求头 POST 给 [exchange]，请求体是空对象，换回
///    `data.token.access_token`。
/// 3. 之后每个请求以 [headerName] 头携带该令牌。
class OAuthTicketTransport extends CredentialTransport {
  const OAuthTicketTransport({
    required this.entry,
    required this.exchange,
    required this.ticketParam,
    required this.ticketHeader,
    required this.headerName,
    required this.stalledAtLogin,
  });

  /// 握手起点。请求它会被带去认证方，认证完再跳回来。
  final Uri entry;

  /// 拿票据换会话令牌的接口。
  final Uri exchange;

  /// 回跳地址里承载一次性票据的查询参数名。
  final String ticketParam;

  /// 换取时票据放进哪个请求头。
  final String ticketHeader;

  /// 会话令牌放进哪个请求头。
  final String headerName;

  /// 链条是不是停在了认证方的登录页，即用户尚未登录。
  final bool Function(Uri terminal, dynamic response) stalledAtLogin;
}

/// 凭据挂在登录链最后一跳的地址片段里，图书馆书目系统属于这一种。
///
/// 链条中间有几跳是网页脚本拼的地址（HTTP 200 的页面里写 `window.location`），原生逐跳跟随
/// 302 走不完，所以让 WebView 从 [entry] 走一遍，在要跳到带着令牌的那一页时拦下。没有第二步
/// 换取：片段里的就是会话令牌，是一段 JWT，之后每个请求以 [headerName] 头携带，不靠 Cookie。
class LandingTokenTransport extends CredentialTransport {
  const LandingTokenTransport({required this.entry, required this.headerName});

  /// 登录的起点。
  final Uri entry;

  /// 令牌放进哪个请求头。
  final String headerName;

  static final _jwt = RegExp(r'eyJ[\w-]+\.[\w-]+\.[\w-]+');

  /// [page] 是落地页时，取出地址片段里的令牌；不是就返回 null。
  ///
  /// 认令牌的样子，不认参数名：同一个网页认两种写法，`#/Home?jwt=…` 与
  /// `#/loginExternal/<令牌>/…`。
  String? tokenIn(Uri page) =>
      page.host == entry.host ? _jwt.firstMatch(page.fragment)?.group(0) : null;
}

/// 从 WebView 的本地存储里读出一个键值。
///
/// 用无头 WebView：加载页面、执行 JS 取值、销毁，全程不出现任何界面，用户无感。
/// 之所以必须借道 WebView，是因为本地存储由浏览器内核持有，原生侧没有别的入口。
///
/// **必须轮询，不能在首次加载结束时读一次就算数。**凭据不是页面一打开就有的：
/// 本科教务的单页应用要先跑 JS、调接口拿到未认证的错误码、跳去认证方换码、再跳
/// 回来，才把凭据写进本地存储——中间隔着好几次导航。在第一次加载结束时读，读到
/// 的必然是空。
///
/// **等不到时要分清为什么。**页面停在认证方的登录页（[atLogin] 认得出）是没登录，
/// 返回 [StorageRead.signedOut]，由调用方唤起登录；停在别处就是没见过的情况，抛出
/// 并写明停在哪里——以前一律当成「没登录」，人点了登录也没用，原因却看不见。
///
/// [rejected] 是服务端刚拒掉的那个值，读到它等于还没读到。本科教务的凭据只管
/// 十二小时，过期后旧值仍留在本地存储里，页面一打开就读得到；要等单页应用发现它
/// 失效、去认证方换回新值写进来，才算取到。不跳过它，重试拿到的还是同一个死凭据，
/// 用户明明登着却被要求登录。
///
/// **被拒的值要在页面读到它之前删掉。**光跳过不够：单页应用拿着本地存储里的旧值，
/// 要先发请求、被拒、再决定去换新的，这段时间页面看上去已经「到了」，取值却一直
/// 是旧的；若被拒的原因其实是 Cookie 没配上对，页面那边用着还好好的，就永远不会换，
/// 只能等满时限报错。删掉之后页面打开时手里没有凭据，直接去 CAS 换一对新的凭据与
/// 会话（换身份时就是靠删掉它换成新身份的，2026-11-28 实测）。按 JWT 自带的过期
/// 时间已经过期的，同样删掉。
///
/// **校外被 WebVPN 网关拦下时替它按一次登录**，与可见的网页一样（见 `WebVpnPass`）。
/// 网关的 Cookie 有效期是滑动的一小时，WebView 里那份一旧，无头页面就停在网关的
/// 登录页，以前要等满时限才报错。
Future<StorageRead> readWebStorage(
  Uri origin,
  String key, {
  required bool Function(Uri page) atLogin,
  String? rejected,
  Duration timeout = const Duration(seconds: 25),
  Duration interval = const Duration(milliseconds: 400),
}) async {
  final headless = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(origin.toString())),
    initialUserScripts: UnmodifiableListView([
      UserScript(
        source: dropDeadTokenScript(key, rejected),
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        allowedOriginRules: {'${origin.scheme}://${origin.host}'},
      ),
    ]),
  );
  final deadline = DateTime.now().add(timeout);

  // **每一次与 WebView 的往返都要有时限。**页面正在跳转时（单页应用跳去认证方再
  // 跳回来），evaluateJavascript 偶尔一直不返回；没有时限的话，循环卡在这一步，
  // 上面那个总时限根本轮不到检查，课表页就一直转圈（2026-12-01 内测：转了一分钟
  // 以上，切网络也没用）。单次超时只当这一轮没读到，下一轮再来。
  const step = Duration(seconds: 3);
  Future<T?> bounded<T>(Future<T> call) =>
      call.then<T?>((v) => v).timeout(step, onTimeout: () => null);

  try {
    await headless.run().timeout(timeout);
    Uri? page;
    var gatewayPressed = false;
    var atLoginRounds = 0;
    while (DateTime.now().isBefore(deadline)) {
      final controller = headless.webViewController;
      if (controller != null) {
        final at = await bounded(controller.getUrl());
        if (at != null) page = Uri.parse(at.toString());
        if (page != null && page.origin == origin.origin) {
          final result = await bounded(controller.evaluateJavascript(
            source: 'window.localStorage.getItem(${jsonEncode(key)})',
          ));
          if (result is String &&
              result.isNotEmpty &&
              result != rejected &&
              !jwtExpired(result)) {
            return StorageRead.found(result);
          }
        }
        // 停在登录页就是没登录，不必等满时限。CAS 登着的时候登录页是服务端 302
        // 直接放行的，页面不会停在那里；连着三轮都在，就是真停下了。
        if (page != null && atLogin(page)) {
          if (++atLoginRounds >= 3) return StorageRead.signedOut(page);
        } else {
          atLoginRounds = 0;
        }
        if (page != null && WebVpn.isLoginPage(page) && !gatewayPressed) {
          gatewayPressed = true;
          await bounded(controller.loadUrl(
              urlRequest: URLRequest(url: WebUri(WebVpn.signIn.toString()))));
        }
      }
      await Future<void>.delayed(interval);
    }
    if (page != null && atLogin(page)) return StorageRead.signedOut(page);
    throw StateError('等了 ${timeout.inSeconds} 秒，$key 还没写进 $origin 的本地存储；'
        '页面停在 $page');
  } finally {
    await bounded(headless.dispose());
  }
}

/// 页面开始加载时跑的一段脚本：本地存储里的 [key] 若是 [rejected]，或者按 JWT 自带
/// 的时间已经过期，就删掉。见 [readWebStorage]。
String dropDeadTokenScript(String key, String? rejected) => '''
(function () {
  try {
    var key = ${jsonEncode(key)}, rejected = ${jsonEncode(rejected)};
    var token = window.localStorage.getItem(key);
    if (!token) return;
    var dead = token === rejected;
    if (!dead) {
      var part = token.split('.')[1];
      if (part) {
        var b64 = part.replace(/-/g, '+').replace(/_/g, '/');
        while (b64.length % 4) b64 += '=';
        var claims = JSON.parse(atob(b64));
        dead = typeof claims.exp === 'number' && claims.exp * 1000 < Date.now() + 30000;
      }
    }
    if (dead) window.localStorage.removeItem(key);
  } catch (e) {}
})();
''';

/// 令牌留一份在 [TokenVault] 里的系统，令牌放在哪个请求头；别的系统是 null。
String? vaultedHeader(CredentialTransport transport) => switch (transport) {
      StorageTokenTransport(:final headerName) || LandingTokenTransport(:final headerName) => headerName,
      _ => null,
    };

/// [readWebStorage] 的签名。测试借它换掉取值的办法，不必起 WebView。
typedef StorageReader = Future<StorageRead> Function(
  Uri origin,
  String key, {
  required bool Function(Uri page) atLogin,
  String? rejected,
});

/// [readWebStorage] 的结果：取到了，或者页面停在了登录页。
class StorageRead {
  const StorageRead.found(String this.value) : page = null;
  const StorageRead.signedOut(Uri this.page) : value = null;

  final String? value;

  /// 没取到时页面停在哪里。
  final Uri? page;
}

/// [walkInWebView] 的签名。测试借它换掉，不必起 WebView。
typedef WebWalker = Future<Uri?> Function(
  Uri entry, {
  bool Function(Uri page)? intercept,
  required bool Function(Uri page) atLogin,
});

/// 在无头 WebView 里打开 [entry]，让它用自己的登录态走完跳转链，返回停下的地址。
///
/// 给 `SessionManager` 在原生换不来会话时兜底用。两种停法：
///
/// - [intercept] 认得的地址：在要跳过去的那一刻拦下，不让页面加载。一次性票据挂在
///   这一跳的地址上，页面一加载就会自己拿去换掉，原生就换不到了。
/// - 加载结束在认证方与网关以外的任何一页：链条走完了，会话已经落在 WebView 里。
///
/// 停在认证方的登录页（[atLogin]）就是 WebView 里也没登录，返回 null。被 WebVPN 网关
/// 拦下时替它按一次登录，与 [readWebStorage] 一样。超过 [timeout] 也返回 null。
Future<Uri?> walkInWebView(
  Uri entry, {
  bool Function(Uri page)? intercept,
  required bool Function(Uri page) atLogin,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final done = Completer<Uri?>();
  void finish(Uri? page) {
    if (!done.isCompleted) done.complete(page);
  }

  var gatewayPressed = false;
  final headless = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(entry.toString())),
    initialSettings: InAppWebViewSettings(useShouldOverrideUrlLoading: intercept != null),
    shouldOverrideUrlLoading: intercept == null
        ? null
        : (controller, action) async {
            final url = action.request.url;
            if (url != null && intercept(Uri.parse(url.toString()))) {
              finish(Uri.parse(url.toString()));
              return NavigationActionPolicy.CANCEL;
            }
            return NavigationActionPolicy.ALLOW;
          },
    onLoadStop: (controller, url) async {
      if (url == null) return;
      final page = Uri.parse(url.toString());
      if (intercept?.call(page) ?? false) return finish(page);
      if (atLogin(page)) return finish(null);
      if (WebVpn.isLoginPage(page)) {
        if (gatewayPressed) return finish(null);
        gatewayPressed = true;
        await controller.loadUrl(
            urlRequest: URLRequest(url: WebUri(WebVpn.signIn.toString())));
        return;
      }
      // 握手的系统要等票据那一跳，中途停下的页面（比如单页应用的壳）不算。
      if (intercept == null && page.host != 'cas.ruc.edu.cn') finish(page);
    },
    onReceivedError: (controller, request, error) {
      if (request.isForMainFrame == true) finish(null);
    },
  );

  try {
    await headless.run().timeout(timeout);
    return await done.future.timeout(timeout, onTimeout: () => null);
  } finally {
    await headless
        .dispose()
        .then<void>((_) {})
        .timeout(const Duration(seconds: 3), onTimeout: () {});
  }
}
