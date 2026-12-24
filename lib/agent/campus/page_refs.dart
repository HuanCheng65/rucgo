/// 网页、通知、活动简介写成大纲时，里面的链接、附件、图片编进对话的短编号表。
library;

import '../tool.dart';
import '../views.dart';
import 'outline.dart';
import 'session.dart';

/// 大纲里的编号接到对话的短编号表上：链接 `l_`、附件 `f_`、块 `mn_` 与 `b_`。出现过的
/// 链接都记为可读。
class PageRefs implements OutlineRefs {
  PageRefs(this.context, this.page);

  final ToolContext context;
  final Uri page;

  /// 这一页给了编号的链接与附件，交给界面：回答里能引用、能放成入口。
  final items = <String, ViewItem>{};

  @override
  String link(Uri url, String text, {bool? attachment}) {
    context.campus.allow(url);
    final att = attachment ?? isAttachment(url, text);
    final page = CampusPage(url: url, title: text, attachment: att);
    final id = context.refs.put(att ? 'f' : 'l', CampusSession.key(url), page);
    items[id] = PageItem(page);
    return id;
  }

  @override
  String block(String prefix, List<int> path, String label) => context.refs
      .put(prefix, '${CampusSession.key(page)} ${path.join('.')}', CampusBlock(url: page, path: path, label: label));

  /// 这一页给了编号的图，读完知道页面标题以后补上来源（[sourced]）。
  final _images = <(String, CampusImage)>[];

  @override
  String image(Uri url, String label) {
    final image = CampusImage(url: url, label: label, page: page);
    final id = context.refs.put('img', _imageKey(url), image);
    _images.add((id, image));
    // 写在页面里的图（data: 地址）没有能打开的网址，不交给界面。
    if (url.data == null) {
      items[id] = PageItem(CampusPage(url: url, title: label.isEmpty ? url.pathSegments.lastOrNull ?? url.host : label));
    }
    return id;
  }

  static String _imageKey(Uri url) => url.data == null ? CampusSession.key(url) : url.toString();

  /// 补上这一页图片的来源：所在页面的标题。
  void sourced(String? title) {
    for (final (_, i) in _images) {
      context.refs.put('img', _imageKey(i.url), CampusImage(url: i.url, label: i.label, source: title, page: page));
    }
  }
}
