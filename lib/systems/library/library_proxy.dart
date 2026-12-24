/// 图书馆的校外访问（libproxy.ruc.edu.cn）：数据库入口与代理地址的换算。
///
/// 代理把每个原网站放在自己的子域名下：
/// `<前缀><原网站的 16 位编号><s|h><会话>.libproxy.ruc.edu.cn`，s 是 https、h 是 http。
/// 编号每个网站固定，前缀与会话在打开入口后才有。会话这一段等于登录凭据，写日志、报错、
/// 显示给人看之前都要先过 [maskProxy]。
library;

import 'package:html/parser.dart' as html;

const _proxyHost = 'libproxy.ruc.edu.cn';

/// 入口要先过统一身份认证，登录过就直接转到数据库的首页。
enum LibraryDatabase {
  wanfang(rid: 84, uid: 195),
  cnki(rid: 114, uid: 249);

  const LibraryDatabase({required this.rid, required this.uid});

  final int rid;
  final int uid;

  Uri get entry => Uri.parse('https://$_proxyHost/entry.do?rid=$rid&uid=$uid');
}

/// 万方几个网站的编号（2026-12-24 实测）。
abstract final class WanfangSites {
  static const home = 'f27dade16e4a484d';
  static const article = '3124ee6ecc3b443d';
  static const search = '4abbcb367e00452f';
  static const download = '98599342efec4a97';

  static const all = [home, article, search, download];
}

/// 是不是代理下的某个数据库网站。登录入口自己不算。
bool isProxied(Uri url) => url.host.toLowerCase().endsWith('.$_proxyHost');

/// 从万方任意一页的地址 [page] 换到它另一个网站 [site] 的 [path]。认不出 [page] 就返回 null。
Uri? wanfangAddress(Uri page, String site, String path) {
  if (!isProxied(page)) return null;
  final label = page.host.toLowerCase().split('.').first;
  for (final known in WanfangSites.all) {
    final at = label.indexOf(known);
    if (at < 0) continue;
    final rest = label.substring(at + known.length);
    if (rest.length < 2 || !'sh'.contains(rest[0])) continue;
    final host = '${label.substring(0, at)}${site}s${rest.substring(1)}.$_proxyHost';
    return Uri(scheme: 'https', host: host, path: path);
  }
  return null;
}

/// 万方点「下载」后先到一页中间页，真正的文件由那一页里的框架去取，地址每次现给。
///
/// [page] 是中间页的地址，[body] 是它的内容；没有那个框架（没有全文、要付费）就返回 null。
Uri? wanfangFile(Uri page, String body) {
  final src = html.parse(body).querySelector('iframe#downloadIframe')?.attributes['src'];
  return src == null || src.isEmpty ? null : page.resolve(src);
}

final _proxied = RegExp(r'[a-z0-9-]+\.libproxy\.ruc\.edu\.cn', caseSensitive: false);

/// 去掉 [text] 里代理地址的子域名，里面有登录凭据。
String maskProxy(String text) => text.replaceAll(_proxied, '***.$_proxyHost');
