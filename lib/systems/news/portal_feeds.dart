import 'news.dart';

/// 门户「资讯中心」的两套来源：微信公众号矩阵与新闻栏目。
///
/// 两套都要门户的登录态（mediacenter 不带会话回 HTTP 401
/// `{"code":"UNAUTHORIZED"}`，新闻栏目跳 CAS），都在 my.ruc.edu.cn 下，所以
/// 校外也能用——这是第一期能做的原因之一：本科生院、图书馆等单位的官网只能在
/// 校内打开，它们发在门户新闻栏目里的那一份却随处可取。

/// 公众号列表（`wechat/account/list`），按门户给的顺序（粉丝多的在前）。
List<NewsSource> parseWechatAccounts(Map<String, dynamic> body) {
  final data = _mediaData(body, 'wechat/account/list');
  final list = data['data'];
  if (list is! List) throw FormatException('公众号列表的 data.data 不是数组：$list');
  return [
    for (final a in list.cast<Map<String, dynamic>>())
      NewsSource(
        kind: NewsSourceKind.wechat,
        id: '${a['id'] as int}',
        unit: a['assetsAccountName'] as String,
        name: a['assetsAccountName'] as String,
        avatar: _httpUrl(a['icon']),
      ),
  ];
}

/// 若干公众号合在一起的一页推文（`wechat/article/list`，带 `ids`）。
///
/// [accounts] 是门户的账号 id 到来源键的对照：推文里只有账号名
/// （`assetsAccountName`），没有账号 id，只能按名字对回去。对不上就抛——说明
/// 门户返回了没问的账号，或者账号改了名而列表还没跟上。
NewsPage parseWechatArticles(
  Map<String, dynamic> body, {
  required Map<String, String> sourceByName,
  required int page,
}) {
  final data = _mediaData(body, 'wechat/article/list');
  final list = data['data'];
  final pager = data['pager'];
  if (list is! List || pager is! Map<String, dynamic>) {
    throw FormatException('推文列表缺少 data 或 pager：${data.keys}');
  }
  final items = [
    for (final a in list.cast<Map<String, dynamic>>())
      NewsItem(
        source: sourceByName[a['assetsAccountName']] ??
            (throw FormatException('推文「${a['title']}」来自没有订阅的账号「${a['assetsAccountName']}」')),
        title: (a['title'] as String).trim(),
        url: Uri.parse(a['url'] as String),
        date: DateTime.parse(a['publishTime'] as String),
        cover: _httpUrl(a['thumb_url']),
      ),
  ];
  return NewsPage(items: items, hasMore: page < (pager['pageTotal'] as int));
}

/// 新闻栏目的全集（`queryAllSiteAndColumn.mo`），按站点分组的顺序摊平。
List<NewsSource> parsePortalColumns(Map<String, dynamic> body) {
  final data = _sudyData(body, 'queryAllSiteAndColumn');
  if (data is! List) throw FormatException('新闻栏目清单的 data 不是数组：$data');
  return [
    for (final site in data.cast<Map<String, dynamic>>())
      for (final column in (site['columns'] as List).cast<Map<String, dynamic>>())
        NewsSource(
          kind: NewsSourceKind.column,
          id: '${site['siteId']}-${column['columnId']}',
          unit: site['siteName'] as String,
          name: column['columnName'] as String,
        ),
  ];
}

/// 一个新闻栏目的一页（`getPortalArticleList16.jsp`）。
///
/// 这个接口按 `beginIndex` 与 `pageSize` 取，回的 `count` 是栏目总条数。
NewsPage parsePortalColumnArticles(
  Map<String, dynamic> body, {
  required String source,
  required int offset,
}) {
  final data = _sudyData(body, 'getPortalArticleList16');
  if (data is! Map<String, dynamic>) throw FormatException('新闻栏目文章的 data 不是对象：$data');
  final articles = (data['articles'] as List).cast<Map<String, dynamic>>();
  final items = [
    for (final a in articles)
      NewsItem(
        source: source,
        title: (a['title'] as String).trim(),
        url: Uri.parse(a['articleUrl'] as String),
        date: _day(DateTime.fromMillisecondsSinceEpoch(
            int.parse(a['publishTimestamp'] as String))),
      ),
  ];
  return NewsPage(
    items: items,
    hasMore: offset + articles.length < (data['count'] as int),
  );
}

DateTime _day(DateTime at) => DateTime(at.year, at.month, at.day);

/// mediacenter 的信封：`{"code":200,"data":{…}}`。
Map<String, dynamic> _mediaData(Map<String, dynamic> body, String api) {
  if (body['code'] != 200) {
    throw FormatException('$api 回了 code ${body['code']}：${body['message']}');
  }
  final data = body['data'];
  if (data is! Map<String, dynamic>) throw FormatException('$api 的 data 不是对象：$data');
  return data;
}

/// 苏迪门户的信封：`{"result":"1","reason":"","data":…}`。
Object? _sudyData(Map<String, dynamic> body, String api) {
  if (body['result'] != '1') {
    throw FormatException('$api 回了 result ${body['result']}：${body['reason']}');
  }
  return body['data'];
}

/// 可用的图片地址，否则 null。
///
/// 门户前端把 `./assets/delete.png` 当作「没有封面」的占位；公众号头像与封面
/// 约一成是 `http://`，安卓已放行明文，照常用。
Uri? _httpUrl(Object? value) {
  if (value is! String) return null;
  final url = Uri.tryParse(value);
  if (url == null || !url.isScheme('http') && !url.isScheme('https')) return null;
  return url;
}
