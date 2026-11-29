import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../net/webvpn.dart';

/// 网页被 WebVPN 网关拦到它的登录页时，替用户按下那个「登录」。
///
/// 那一页只有一个按钮，点了就是跳 [WebVpn.signIn]；WebView 里登着 CAS 时一路换票
/// 回来，网关再凭登录页留下的 `resGoAuthUrl` 把人送回原来要去的地址（2026-11-29
/// 在浏览器里走通）。CAS 没登录时则停在 CAS 的登录页，由用户自己登。
///
/// 网页这一侧不借用原生客户端的网关登录：两边的 Cookie 本来就各存各的，网关的
/// Cookie 由 WebView 自己领，正好与它的 CAS 会话配套。
///
/// 每个 WebView 只替按一次。登完 CAS 又回到网关登录页，说明网关不收这个账号或者
/// 流程变了；再按只会在两处之间来回跳，不如把网关自己的页面留给用户看。
class WebVpnPass {
  bool _pressed = false;

  Future<void> onLoadStop(InAppWebViewController controller, WebUri? url) async {
    if (_pressed || url == null) return;
    if (!WebVpn.isLoginPage(Uri.parse(url.toString()))) return;
    _pressed = true;
    await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(WebVpn.signIn.toString())));
  }
}
