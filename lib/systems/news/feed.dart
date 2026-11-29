import 'news.dart';

/// 信息流里一路来源已经取到的部分。
///
/// 「一路」通常是一个来源；公众号例外：订阅的几个公众号合成一路，门户的接口
/// 本来就能一次按多个账号取、合着翻页，分开取只会多打几倍的请求。
class FeedLane {
  const FeedLane({
    required this.items,
    required this.pages,
    required this.hasMore,
    this.next,
  });

  const FeedLane.empty() : items = const [], pages = 0, hasMore = true, next = null;

  /// 已取到的条目，按取到的顺序。
  final List<NewsItem> items;

  /// 已取了几页。
  final int pages;

  /// 后面还有没有页。还没取过时为真。
  final bool hasMore;

  /// 官网栏目下一页的地址，见 [NewsPage.next]。
  final Uri? next;

  FeedLane append(NewsPage page) => FeedLane(
        items: [...items, ...page.items],
        pages: pages + 1,
        hasMore: page.hasMore,
        next: page.next,
      );

  /// 这一路取到的最早的日期。一条都没有时为 null。
  DateTime? get oldest => items.isEmpty
      ? null
      : items.map((i) => i.date).reduce((a, b) => a.isBefore(b) ? a : b);
}

/// 把各路合成一条按日期排的信息流时，哪些条目可以放心显示、接下来该取哪几路。
class FeedView {
  const FeedView({required this.items, required this.next, required this.complete});

  /// 可以显示的条目，新的在前，同一篇只出现一次。
  final List<NewsItem> items;

  /// 要往下翻时该取下一页的那几路。
  final List<String> next;

  /// 每一路都取完了。
  final bool complete;
}

/// 合并各路。
///
/// 各路是分别翻页的，所以不能把各路的第一页排在一起就算数：甲路第一页一直排到
/// 上个月，乙路第一页只到前天，那么前天以前的部分里乙路还没取，排出来会缺。
///
/// 办法是取一条水位线：**每一路还有后续页的，它已取到的最早日期里最晚的那个**。
/// 比水位线新的日子，每一路都已经取全了，可以显示；水位线那一天及更早的先不显示，
/// 等压着水位线的那几路（[FeedView.next]）再取一页。都取完了就没有水位线，全部
/// 显示。
///
/// [failed] 里的路不参与：它们取不到，等着它们会让整条信息流卡住。界面另外说明
/// 哪几路失败了。还没取过第一页的路压着水位线——它们的第一页要先到。
FeedView mergeFeed(Map<String, FeedLane> lanes, {Set<String> failed = const {}}) {
  final live = {
    for (final MapEntry(:key, :value) in lanes.entries)
      if (!failed.contains(key)) key: value,
  };

  DateTime? watermark;
  var blocked = false;
  for (final lane in live.values) {
    if (!lane.hasMore) continue;
    final oldest = lane.oldest;
    if (oldest == null) {
      blocked = true;
      continue;
    }
    if (watermark == null || oldest.isAfter(watermark)) watermark = oldest;
  }

  final next = [
    for (final MapEntry(:key, :value) in live.entries)
      if (value.hasMore && (value.oldest == null || value.oldest == watermark)) key,
  ];

  final seen = <String>{};
  final items = <NewsItem>[];
  if (!blocked) {
    for (final lane in live.values) {
      for (final item in lane.items) {
        if (watermark != null && !item.date.isAfter(watermark)) continue;
        if (seen.add(item.key)) items.add(item);
      }
    }
  }
  // 同一天里按来源与原顺序稳定排列：sort 不稳定，先记下位置。
  final order = {for (final (i, item) in items.indexed) item: i};
  items.sort((a, b) {
    final byDate = b.date.compareTo(a.date);
    return byDate != 0 ? byDate : order[a]!.compareTo(order[b]!);
  });

  return FeedView(items: items, next: next, complete: next.isEmpty && !blocked);
}
