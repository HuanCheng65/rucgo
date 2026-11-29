/// 资讯订阅的数据模型：来源、条目、一页条目。
///
/// 「来源」是能订阅的最小单位：一个官网栏目、一个公众号、一个门户新闻栏目。三类
/// 来源的取法各不相同（见 [NewsSourceKind]），取回来的条目却是同一个形状，信息流
/// 只认这个形状，不关心它从哪来。
library;

/// 来源的种类。每一种对应一个取数的办法。
enum NewsSourceKind {
  /// 学院、部门官网上的一个栏目，抓静态列表页。见 `gpowersoft.dart`。
  site,

  /// 门户「资讯中心」里的一个微信公众号。
  wechat,

  /// 门户「资讯中心」里的一个新闻栏目。
  column,
}

/// 一个可订阅的来源。
class NewsSource {
  const NewsSource({
    required this.kind,
    required this.id,
    required this.unit,
    required this.name,
    this.avatar,
  });

  final NewsSourceKind kind;

  /// 同一种类里唯一。官网栏目是目录里写的 id（如 `info.xygg`），公众号是门户给
  /// 的账号 id，新闻栏目是「站点 id-栏目 id」。
  final String id;

  /// 所属单位，如「信息学院」「本科生院」。公众号没有栏目一说，这里放账号名。
  final String unit;

  /// 栏目名，如「学院公告」。公众号与 [unit] 相同。
  final String name;

  /// 公众号头像。别的来源没有。
  final Uri? avatar;

  /// 订阅记录里存的键。种类与 id 合在一起才唯一：公众号 3 与某个官网栏目可以
  /// 都叫 3。
  String get key => '${kind.name}:$id';

  /// 列表与筛选里显示的名字。单位与栏目同名（公众号）时不重复写两遍。
  String get label => unit == name ? name : '$unit · $name';
}

/// 信息流里的一条。
class NewsItem {
  const NewsItem({
    required this.source,
    required this.title,
    required this.url,
    required this.date,
    this.cover,
  });

  /// 来自哪个来源的 [NewsSource.key]。
  final String source;

  final String title;

  /// 原文地址。打开就是这个网页，本应用不另取正文。
  final Uri url;

  /// 发布日期，只到天。三类来源都只给到天（门户新闻栏目给毫秒时间戳，但同一天
  /// 里的先后对信息流没有意义，统一截到天，排序才可比）。
  final DateTime date;

  /// 封面图。只有公众号推文有。
  final Uri? cover;

  /// 去重与记已读用的键，见 [newsKey]。
  String get key => newsKey(url);
}

/// 一条原文地址的规范形式。
///
/// 同一篇文章会以不同的写法出现：学院公告栏目转引教育公告栏目的文章（相对路径
/// 不同、解析后相同），门户新闻栏目给的地址里多一个斜杠
/// （`jiaowu.ruc.edu.cn//gnsz/…`），同一站点 http 与 https 两种都有，公众号地址
/// 带 `#rd` 片段。这些都指同一篇，要当成一条。
String newsKey(Uri url) {
  final path = url.path.replaceAll(RegExp('/{2,}'), '/');
  final query = url.hasQuery ? '?${url.query}' : '';
  return '${url.host.toLowerCase()}$path$query';
}

/// 一个来源的一页。
class NewsPage {
  const NewsPage({required this.items, required this.hasMore, this.next});

  final List<NewsItem> items;

  /// 这个来源后面还有没有页。
  final bool hasMore;

  /// 官网栏目下一页的地址。官网的页号不一定能算出来（博达的页号倒着编），
  /// 只能从这一页里读出来，下一次照着取。门户的来源按页码翻，这里为空。
  final Uri? next;
}

/// 来源的页面能取到，但按目录里写的规则读不出条目。
///
/// 与「网络不通」分开：这通常是学院改了版，或者被防护设备拦成了验证页，需要改
/// 目录里的规则，重试没有用。
class NewsFormatError implements Exception {
  const NewsFormatError(this.source, this.message);

  final String source;
  final String message;

  @override
  String toString() => 'NewsFormatError($source): $message';
}
