import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 凭据随请求发出的方式。
///
/// 实测下来学校的系统用了两种，差别足够大，必须在类型上区分：Cookie 由 Cookie
/// 罐自动携带，什么都不用做；而本科教务的凭据是一段 JWT，存在 WebView 的本地
/// 存储里、以自定义请求头发送，Cookie 罐对它完全无效。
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

/// 从 WebView 的本地存储里读出一个键值，取不到返回 null。
///
/// 用无头 WebView：加载页面、执行 JS 取值、销毁，全程不出现任何界面，用户无感。
/// 之所以必须借道 WebView，是因为本地存储由浏览器内核持有，原生侧没有别的入口。
///
/// **必须轮询，不能在首次加载结束时读一次就算数。**凭据不是页面一打开就有的：
/// 本科教务的单页应用要先跑 JS、调接口拿到未认证的错误码、跳去认证方换码、再跳
/// 回来，才把凭据写进本地存储——中间隔着好几次导航。在第一次加载结束时读，读到
/// 的必然是空。
Future<String?> readWebStorage(
  Uri origin,
  String key, {
  Duration timeout = const Duration(seconds: 25),
  Duration interval = const Duration(milliseconds: 400),
}) async {
  final headless = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(origin.toString())),
  );
  await headless.run();

  try {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final controller = headless.webViewController;
      if (controller != null) {
        final result = await controller.evaluateJavascript(
          source: 'window.localStorage.getItem(${jsonEncode(key)})',
        );
        if (result is String && result.isNotEmpty) return result;
      }
      await Future<void>.delayed(interval);
    }
    return null;
  } finally {
    await headless.dispose();
  }
}
