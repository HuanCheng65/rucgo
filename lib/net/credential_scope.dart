/// 登录凭证能随请求发到哪里。
///
/// 不列「哪些系统要登录」：列不全，跳转随时会到没见过的子域名（图书馆就会跳到 opac）。
/// 管的是凭证自己：各站点的 Cookie 本来就只回到发它的站点，要管的是下面这几种：
///
/// - WebVPN 的凭证作用于整个 `ruc.edu.cn`，照作用域发，看一篇公开新闻也会带上它。只发给
///   网关自己和拦下过请求的站点（[gated]），而且只走 https。
/// - 明文 http 上不带认证方的 Cookie、标了 Secure 的、作用于整个学校域名的。各站点自己的
///   会话照带：财务系统只有 http，不带就用不了。
library;

import 'package:cookie_jar/cookie_jar.dart';

import 'webvpn.dart';

/// 认证方与网关：登录链条会途经它们。
const identityHosts = {'cas.ruc.edu.cn', 'v.ruc.edu.cn', WebVpn.host};

bool isIdentityHost(String host) => identityHosts.contains(host.toLowerCase());

/// [cookies] 里能随发往 [uri] 的请求带上的那些。[gated] 是被 WebVPN 拦下过的主机。
List<Cookie> sendableCookies(Uri uri, Iterable<Cookie> cookies, Set<String> gated) {
  final host = uri.host.toLowerCase();
  final secure = uri.scheme == 'https';
  if (!secure && isIdentityHost(host)) return [];
  return [
    for (final c in cookies)
      if (WebVpn.cookieNames.contains(c.name)
          ? secure && (host == WebVpn.host || gated.contains(host))
          : secure || !(c.secure || _schoolWide(c)))
        c,
  ];
}

bool _schoolWide(Cookie cookie) {
  final domain = cookie.domain?.toLowerCase();
  return domain == WebVpn.cookieDomain || domain == '.${WebVpn.cookieDomain}';
}

/// 按 [sendableCookies] 发 Cookie 的罐子；存、删都原样交给 [inner]。
class ScopedCookieJar implements CookieJar {
  ScopedCookieJar(this.inner, this.gated);

  final CookieJar inner;
  final Set<String> gated;

  @override
  bool get ignoreExpires => inner.ignoreExpires;

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async =>
      sendableCookies(uri, await inner.loadForRequest(uri), gated);

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) => inner.saveFromResponse(uri, cookies);

  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) => inner.delete(uri, withDomainSharedCookie);

  @override
  Future<void> deleteAll() => inner.deleteAll();
}

/// 网站在校外要经 WebVPN 才能访问，又没有可用的 https：带着凭证走明文不安全，不带就打不开。
class OffCampusBlocked implements Exception {
  OffCampusBlocked(this.url);

  final Uri url;

  @override
  String toString() => '${url.host} 在校外无法访问，请连接校园网后重试';
}

Uri toHttps(Uri url) =>
    url.replace(scheme: 'https', port: url.hasPort && url.port != 80 ? url.port : null);

/// 支持 https、但学校的链接多半还写着 http 的网站（2026-12-24 逐个试过，证书都受信任）。
const _httpsSites = {
  'ae.ruc.edu.cn', 'ang.ruc.edu.cn', 'art.ruc.edu.cn', 'aseds.ruc.edu.cn', 'bwb.ruc.edu.cn', //
  'dis.ruc.edu.cn', 'grs.ruc.edu.cn', 'hr.ruc.edu.cn', 'info.ruc.edu.cn', 'jcb.ruc.edu.cn',
  'jcr.ruc.edu.cn', 'marx.ruc.edu.cn', 'pd.ruc.edu.cn', 'sard.ruc.edu.cn', 'sce.ruc.edu.cn',
  'srs.ruc.edu.cn', 'stat.ruc.edu.cn', 'www.rmbs.ruc.edu.cn', 'zz.ruc.edu.cn',
};

/// 支持 https 的网站改走 https，别的原样。
Uri preferHttps(Uri url) =>
    url.scheme == 'http' && _httpsSites.contains(url.host.toLowerCase()) ? toHttps(url) : url;
