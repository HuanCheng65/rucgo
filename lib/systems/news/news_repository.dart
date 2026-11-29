import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../../net/http_client.dart';
import '../json.dart';
import 'news.dart';
import 'portal_feeds.dart';
import 'site_catalog.dart';
import 'site_list.dart';

/// 资讯订阅的取数。
///
/// 两条路：官网栏目是公开的静态网页，不需要登录，直接取；公众号与新闻栏目在门户
/// 里，走 [SessionManager] 带上门户的登录态。
///
/// 官网也走应用共用的 [RucHttp]：校外时资助中心一类的站会被 WebVPN 网关拦下，
/// 它会先用 CAS 登录网关再重发（见 `webvpn.dart`），自己另起一个客户端就没有这一层。
class NewsRepository {
  NewsRepository(this._sessions);

  final SessionManager _sessions;

  static const _host = 'https://my.ruc.edu.cn';

  /// 资讯中心那个模块的调用来源标识，照抄网页的请求（见 PortalRepository 里关于
  /// `_p` 的说明：传错不报错，只回空）。
  static const _source = 'YXM9MiZwPTEmbT1OJg__';

  /// 每页条数。公众号与新闻栏目由我们定；官网栏目每页多少条是站点定的。
  static const pageSize = 20;

  /// 官网栏目的一页。[url] 是第一页（[SiteChannel.first]）或上一页给出的
  /// [NewsPage.next]，[page] 是它是第几页。
  Future<NewsPage> sitePage(SiteChannel channel, Uri url, int page) async {
    // 跟随跳转（好几个站从 http 跳到 https），相对链接按最终地址解析。
    final (landed, response) = await _sessions.http.trace(url);
    final body = response.data;
    if (response.statusCode != 200 || body is! String) {
      throw StateError('${channel.id} 第 $page 页：$landed 回了 HTTP ${response.statusCode}');
    }
    return parseSiteList(body, channel, page: page, pageUrl: landed);
  }

  Future<List<NewsSource>> wechatAccounts() async {
    final response = await _sessions.post(portalSystem,
        Uri.parse('$_host/mediacenter/matrix/media/internalHmac/wechat/account/list'),
        const <String, Object?>{});
    return parseWechatAccounts(asJsonObject(response.data));
  }

  /// 若干公众号合在一起的第 [page] 页（从 1 起）。
  ///
  /// [accounts] 的 id 是门户的账号 id；推文里只有账号名，靠它对回来源。
  Future<NewsPage> wechatPage(List<NewsSource> accounts, int page) async {
    final response = await _sessions.post(
      portalSystem,
      Uri.parse('$_host/mediacenter/matrix/media/internalHmac/wechat/article/list'),
      {
        'ids': [for (final a in accounts) int.parse(a.id)],
        'page': {'currentPage': page, 'pageSize': pageSize},
      },
    );
    return parseWechatArticles(
      asJsonObject(response.data),
      sourceByName: {for (final a in accounts) a.unit: a.key},
      page: page,
    );
  }

  Future<List<NewsSource>> portalColumns() async {
    final response = await _sessions.get(portalSystem,
        Uri.parse('$_host/sopplus/mobile/queryAllSiteAndColumn.mo'));
    return parsePortalColumns(asJsonObject(response.data));
  }

  /// 新闻栏目 [column] 的第 [page] 页（从 1 起）。
  Future<NewsPage> columnPage(NewsSource column, int page) async {
    final [siteId, columnId] = column.id.split('-');
    final offset = (page - 1) * pageSize;
    final response = await _sessions.get(
      portalSystem,
      Uri.parse('$_host/mnews/_web/customized/getPortalArticleList16.jsp')
          .replace(queryParameters: {
        '_p': _source,
        'pageSize': '$pageSize',
        'beginIndex': '$offset',
        'siteId': siteId,
        'columnId': columnId,
        'forceHttps': '1',
      }),
    );
    // 这个 JSP 回的是 text/html，dio 不替我们解析；末尾还跟着几十行空行。
    return parsePortalColumnArticles(asJsonObject(response.data),
        source: column.key, offset: offset);
  }
}
