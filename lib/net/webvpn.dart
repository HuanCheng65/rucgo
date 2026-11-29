/// 学校的 WebVPN 网关（深圳华域通信的产品）。
///
/// **它不改写地址。**一大批 `*.ruc.edu.cn` 的域名在校内外都解析到网关
/// （106.120.213.214），网关按 Host 反向代理，请求地址与在校内时一模一样。所以
/// 应用里的各个地址不用为校外换写法，要处理的只有一件事：被网关拦下时先登录网关。
///
/// 2026-11-29 实测的行为：
///
/// - **按站点放行，校内来源一律放行。**校外不带凭据时，研究生院、学工部这些站
///   照常返回；资助中心、微人大、心理健康平台等则 302 到 [isLoginPage] 认得的
///   地址，查询串 `redirect_authurl` 是原地址。
/// - **登录走标准 CAS。**[signIn] 跳 CAS 换票再回到网关，持有 CAS 会话时不需要
///   用户做任何事。没有 `resGoAuthUrl` Cookie 时落在门户 [isPortal]；有的话（网页
///   先打开过登录页）则跳回那个原地址。
/// - **凭据是两个 Cookie**，`HuauAuthName` 与 `HuauAuthNameLogin`，作用域是整个
///   `.ruc.edu.cn`，缺一个都会被拦。前者每次响应都换新值、有效期滑动一小时。
abstract final class WebVpn {
  static const host = 'webvpn.ruc.edu.cn';

  /// 网关凭据所在的两个 Cookie，作用于整个 [cookieDomain]。
  static const cookieNames = {'HuauAuthName', 'HuauAuthNameLogin'};
  static const cookieDomain = 'ruc.edu.cn';

  /// 用 CAS 登录网关的入口。网页上「登录」按钮做的就是跳到这里。
  static final signIn = Uri.parse('https://$host/huauauth/caslogin');

  /// 网关拦下请求时送去的登录页。
  static bool isLoginPage(Uri url) =>
      url.host == host && url.path == '/login/index';

  /// 登录成功、没有待返回的原地址时落在的门户页。
  static bool isPortal(Uri url) => url.host == host && url.path == '/admin/index';
}
