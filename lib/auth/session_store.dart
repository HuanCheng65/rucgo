import 'dart:io' as io;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as webview;
import 'package:path_provider/path_provider.dart';

/// 原生侧的 Cookie 罐，以及把 WebView 里的登录态搬运过来的通道。
///
/// 整个架构的地基就在这里：用户在 WebView 里真人登录一次，登录态以 Cookie
/// 的形式被复制到原生 HTTP 客户端，之后聚合各系统数据的请求全部由原生发出。
/// 不接触密码，不模拟验证码。
class SessionStore {
  SessionStore._(this.jar);

  final PersistCookieJar jar;

  static Future<SessionStore> open() async {
    final dir = await getApplicationSupportDirectory();
    final jar = PersistCookieJar(
      // 校内各系统的登录态几乎都是会话 Cookie。不落盘则每次冷启动都要重新
      // 登录，这个应用就失去了意义。
      persistSession: true,
      storage: FileStorage('${dir.path}/cookies/'),
    );
    return SessionStore._(jar);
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
          if (seen.add(c.name)) io.Cookie(c.name, c.value.toString()),
      ];
      if (fresh.isEmpty) continue;

      await jar.saveFromResponse(origin, fresh);
      saved += fresh.length;
    }
    return saved;
  }

  Future<List<io.Cookie>> cookiesFor(Uri origin) => jar.loadForRequest(origin);

  /// 清空原生与 WebView 两侧的登录态。两侧都要清，否则重新登录时 WebView
  /// 会拿旧 Cookie 直接跳过登录页，看起来像是清除失败。
  Future<void> clear() async {
    await jar.deleteAll();
    await webview.CookieManager.instance().deleteAllCookies();
  }
}
