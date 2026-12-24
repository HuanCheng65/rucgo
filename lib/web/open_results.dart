import '../net/page_render.dart';
import 'open_web.dart';

/// 用电脑版的页面：各家手机版的写法变得更勤，百度手机版还夹着更多自家内容。相当于浏览器
/// 里的「请求桌面版网站」。
const _desktop =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36';

/// 在不可见的浏览器里打开一家搜索引擎的结果页。[until] 见 [renderPage]。
Future<({Uri url, String html})> openSearchResults(Uri address, {String? until}) =>
    renderPage(address, userAgent: _desktop, until: until, allow: (url) => OpenWeb.refusal(url) == null);
