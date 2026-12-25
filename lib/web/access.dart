import '../agent/campus/session.dart' show CampusResponse;
import 'papers.dart';
import 'search.dart';

/// 读一个网页，交回最后停在的地址和内容。
typedef WebFetch = Future<CampusResponse> Function(Uri url);

/// 联网要用的几样，按设置配好。关闭联网时没有这一份。
class WebAccess {
  const WebAccess({required this.search, required this.papers, required this.open, required this.render, this.hosted});

  final WebSearch search;
  final PaperSearcher papers;

  /// 手机直接取，见 `OpenWeb`。
  final WebFetch open;

  /// 在不可见的浏览器里打开，等脚本把内容画出来。
  final WebFetch render;

  /// 手机读不到时由搜索服务代读，正文是 Markdown。没选这样的服务时为空。
  final Future<({String title, String content})> Function(Uri url)? hosted;
}
