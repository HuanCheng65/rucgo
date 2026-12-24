import 'dart:io' as io;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as webview;
import 'package:path_provider/path_provider.dart';

import '../net/webvpn.dart';
import 'session_cipher.dart';

/// 原生侧的 Cookie 罐，以及把 WebView 里的登录态搬运过来的通道。
///
/// 整个架构的地基就在这里：用户在 WebView 里真人登录一次，登录态以 Cookie
/// 的形式被复制到原生 HTTP 客户端，之后聚合各系统数据的请求全部由原生发出。
/// 不接触密码，不模拟验证码。
class SessionStore {
  SessionStore._(this.jar);

  final CookieJar jar;

  static Future<SessionStore> open({io.Directory? base}) async {
    final dir = base ?? await getApplicationSupportDirectory();
    final jar = PersistCookieJar(
      // 校内各系统的登录态几乎都是会话 Cookie。不落盘则每次冷启动都要重新
      // 登录，这个应用就失去了意义。
      persistSession: true,
      storage: SealedCookieStorage('${dir.path}/cookies'),
    );
    return SessionStore._(LatestValueJar(jar));
  }

  /// 依次从各来源把 WebView 里的 Cookie 复制进原生 Cookie 罐，返回复制的条数。
  ///
  /// 来源按路径从浅到深排列，**同名 Cookie 只保留最先出现的那一份**。去重是必
  /// 需的：Android 的 CookieManager 在查询较深路径时会连带返回浅路径上的
  /// Cookie，若对 `/` 与 `/cas/` 各存一份，同一个 Cookie 会在后续请求的
  /// Cookie 头里出现两次。保留最先出现（路径最浅）的那份，还能让它对更多路径
  /// 生效。
  ///
  /// 登录过程中会被反复调用，返回 0 是正常的中间状态而非错误，因此不抛异常。
  /// 真正该报错的是「探针已经通过却一条 Cookie 都没有」，那个矛盾由调用方判断。
  ///
  /// Android 返回的是不含 Domain/Path/Expires 属性的裸键值对，所以按查询所用
  /// 的来源写入，有效性交给服务端判断。HttpOnly 的 Cookie 也在其中——门户的
  /// sudyLoginToken、CAS 的 CASTGC 都属此类。
  Future<int> harvest(List<Uri> origins) async {
    final seen = <String>{};
    var saved = 0;

    for (final origin in origins) {
      final cookies = await webview.CookieManager.instance()
          .getCookies(url: webview.WebUri(origin.toString()));
      final fresh = [
        for (final c in cookies)
          if (seen.add(c.name)) harvested(c.name, c.value.toString()),
      ];
      if (fresh.isEmpty) continue;

      await jar.saveFromResponse(origin, fresh);
      saved += fresh.length;
    }
    return saved;
  }

  /// 把 WebView 给的一条裸键值对还原成罐子里该有的样子。
  ///
  /// 路径写死在根上。WebView 给的是不含 Path 的裸键值对，若不指定，Cookie 罐会拿
  /// **查询时用的那个地址**的路径去填——那是我们自己的查法，不是这条 Cookie 的属
  /// 性。CAS 的 SESSION 就是这样被存成 `/cas/`，而服务端后来自己下发的同一条存在
  /// `/cas`，两条并存。
  ///
  /// WebVPN 网关的两个 Cookie 还要写回它们本来的作用域 `.ruc.edu.cn`。这样它们与
  /// 原生自己登录网关领到的那份同键，后到的替换先到的：网页里过了 CAS 的二次身份
  /// 验证，原生请求随即用得上，不必指望 CAS 把这次验证记在会话上。写成主机 Cookie
  /// 则会成为某个主机上永不更新的副本、与原生那份一同发出，而网关只认先出现的那个
  /// （2026-11-29 实测），副本一旧，原生请求就再也过不了网关。
  static io.Cookie harvested(String name, String value) {
    final cookie = io.Cookie(name, value)..path = '/';
    if (WebVpn.cookieNames.contains(name)) cookie.domain = '.${WebVpn.cookieDomain}';
    return cookie;
  }

  Future<List<io.Cookie>> cookiesFor(Uri origin) => jar.loadForRequest(origin);

  /// 换身份时清掉旧身份留下的东西：原生 Cookie 罐整个清空，WebView 里除了
  /// [keepHosts] 之外各系统的 Cookie 删掉，[storageOrigins] 的本地存储也删掉
  /// （本科教务的凭据在那里）。
  ///
  /// 留下的是 CAS 与门户：它们已经在 WebView 里换成了新身份，接着由 [harvest]
  /// 搬进原生罐。
  Future<void> forgetSites({
    required List<Uri> origins,
    required Set<String> keepHosts,
    required List<Uri> storageOrigins,
  }) async {
    await jar.deleteAll();
    final cookies = webview.CookieManager.instance();
    for (final origin in origins) {
      if (keepHosts.contains(origin.host)) continue;
      await cookies.deleteCookies(
          url: webview.WebUri(origin.toString()), path: origin.path);
    }
    for (final origin in storageOrigins) {
      await webview.WebStorageManager.instance()
          .deleteOrigin(origin: '${origin.scheme}://${origin.host}');
    }
  }

  /// 清空原生与 WebView 两侧的登录态。两侧都要清，否则重新登录时 WebView
  /// 会拿旧 Cookie 直接跳过登录页，看起来像是清除失败。
  Future<void> clear() async {
    await jar.deleteAll();
    await webview.CookieManager.instance().deleteAllCookies();
    // 本科教务的凭据不在 Cookie 里，在它页面的本地存储里，一并删掉。
    await webview.WebStorageManager.instance().deleteAllData();
  }
}

/// 同一个请求里不会带两个同名 Cookie：新写入的一份会把可能与它一同发出的旧份挤掉。
///
/// **这不是洁癖，是修一个会让登录态无声失效的错。**2026-09-01 在模拟器上看到
/// `cas.ruc.edu.cn` 底下存着两条 `SESSION`：一条在 `/cas/`（登录时从 WebView 采集
/// 来的），一条在 `/cas`（后来服务端自己下发的）。两条的路径都匹配 `/cas/login`，
/// 于是请求头里带着两个 `SESSION`；cookie_jar 按路径由长到短排，`/cas/` 排在前面，
/// 服务端读到的正是那条陈的。CAS 于是把人打回登录页——界面上显示「需要重新登录」，
/// 可用户一点登录，CAS 连密码都不问就放行了，因为票据授予 Cookie 一直是好的，缺的
/// 只是一份没过期的会话。
///
/// **按名字一刀切是不行的。**同一台主机上同名 Cookie 可以有各自的作用域：
/// `my.ruc.edu.cn` 的 `/sopplus/` 与 `/cas/` 各有一个 `SESSION`，它们不会出现在同
/// 一个请求里，本来就该各存各的。所以只清理那些**路径与新来者相互匹配**的，也就是
/// 真的会被一起发出去的。
///
/// 只管主机自己的那批（`hostCookies`）。带 `Domain` 属性的共享 Cookie 存在另一处，
/// 目前没见过重复，不去动没见过的东西。
class LatestValueJar implements CookieJar {
  LatestValueJar(this._inner);

  final PersistCookieJar _inner;

  /// 罐子只从磁盘载入一次，载完才放行。cookie_jar 自己不挡：几个请求同时第一次用到时
  /// 各载一遍，后载完的会把先到的请求刚写进去的盖掉。取密钥要等一会儿，更容易撞上。
  Future<void>? _loaded;
  Future<void> _ready() => _loaded ??= _inner.forceInit().onError((Object error, StackTrace stack) {
        _loaded = null;
        Error.throwWithStackTrace(error, stack);
      });

  /// 按主机串行写入：避免并发请求同时改写同一个 host 的内存表与落盘文件。
  final _hostLocks = <String, Future<void>>{};

  @override
  bool get ignoreExpires => _inner.ignoreExpires;

  @override
  Future<List<io.Cookie>> loadForRequest(Uri uri) async {
    await _ready();
    return _inner.loadForRequest(uri);
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<io.Cookie> cookies) {
    if (cookies.isEmpty) return Future<void>.value();
    final host = uri.host;
    final previous = _hostLocks[host] ?? Future<void>.value();
    final next = previous.then((_) => _save(uri, cookies));
    final settled = next.then((_) {}, onError: (Object _) {});
    _hostLocks[host] = settled;
    settled.whenComplete(() {
      if (identical(_hostLocks[host], settled)) _hostLocks.remove(host);
    });
    return next;
  }

  Future<void> _save(Uri uri, List<io.Cookie> cookies) async {
    await _ready();
    // 先读一次，把该主机存在磁盘上的那批载进内存。PersistCookieJar 是懒加载的，
    // 少了这一步，下面清理的是一张还没填的表，旧值会在写入之后原样回来。
    await _inner.loadForRequest(uri);

    // **必须先转回 dynamic 再遍历。**从磁盘载入时，这张表是一个
    // `Map<String, Map<String, dynamic>>` 上的 `cast` 视图，静态类型写着
    // `SerializableCookie`，实际不是；直接遍历它的 value 会在转换处抛
    // `_Map<String, dynamic> is not a subtype of Map<String, SerializableCookie>`。
    // cookie_jar 自己读写这张表时也是先这么转一道。
    final stored =
        _inner.hostCookies[uri.host]?.cast<String, Map<String, dynamic>>();
    if (stored != null) {
      for (final cookie in cookies) {
        final incoming = cookie.path ?? _dirOf(uri.path);
        for (final entry in stored.entries.toList()) {
          if (_overlaps(entry.key, incoming)) entry.value.remove(cookie.name);
        }
      }
    }

    // 清理只改了内存，落盘由这一步一并完成——它会把整张表重写。
    await _inner.saveFromResponse(uri, cookies);
  }

  /// 两个 Cookie 路径会不会同时命中某一个请求。
  ///
  /// 判据要双向：新来的可能比存量宽（采集时一律写在根上，要盖掉 `/cas` 那条），
  /// 也可能比存量窄（服务端下发 `/cas`，要盖掉采集来的 `/cas/`）。
  static bool _overlaps(String a, String b) =>
      _covers(a, b) || _covers(b, a);

  /// [cookiePath] 这条 Cookie 会不会随着发往 [urlPath] 的请求一起发出。
  ///
  /// 与 RFC 6265 的路径匹配一致：根路径匹配一切；完全相同匹配；否则要求前缀相同，
  /// 且断点落在分隔符上——`/docs` 不匹配 `/docsets`。
  static bool _covers(String urlPath, String cookiePath) {
    if (cookiePath.isEmpty || cookiePath == '/' || urlPath == cookiePath) {
      return true;
    }
    if (!urlPath.startsWith(cookiePath)) return false;
    return cookiePath.endsWith('/') || urlPath[cookiePath.length] == '/';
  }

  /// 地址所在的「目录」，即最后一个分隔符之前的部分。
  ///
  /// Cookie 没写 `Path` 时，规范就按这个来定它的作用域，cookie_jar 也是这么存的。
  static String _dirOf(String path) {
    final cut = path.lastIndexOf('/');
    return cut <= 0 ? '/' : path.substring(0, cut + 1);
  }

  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) async {
    await _ready();
    await _inner.delete(uri, withDomainSharedCookie);
  }

  @override
  Future<void> deleteAll() async {
    await _ready();
    await _inner.deleteAll();
  }
}
