import '../net/page_render.dart';
import 'open_web.dart';

/// 在不可见的浏览器里打开一家搜索引擎的结果页。[until] 见 [renderPage]。
///
/// 用 WebView 自己的标识，拿手机版的页面。以前写成电脑上的 Chrome，和屏幕、系统等特征对不上，
/// 网站给的页面也因此时好时坏。
Future<({Uri url, String html})> openSearchResults(Uri address, {String? until}) => renderPage(
  address,
  until: until,
  settle: const Duration(seconds: 4),
  allow: (url) => OpenWeb.refusal(url) == null,
);
