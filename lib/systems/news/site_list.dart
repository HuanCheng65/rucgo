import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'news.dart';
import 'site_catalog.dart';

/// 读官网栏目的一页列表。
///
/// 这些站是静态发布的：没有接口，列表页就是数据。用 CSS 选择器按目录里写的模板
/// 取，不做「自动认出哪里是列表」的猜测——猜错时只会悄悄漏条目，而选择器取不到
/// 东西时会明确报错（[NewsFormatError]），提示该改目录了。
///
/// [pageUrl] 是这一页的地址，条目里的相对链接按它解析：栏目里转引别的栏目、
/// 别的站点的文章很常见（如 `../../rcpy/jygg/xxx.htm`、整串的研招网地址）。
NewsPage parseSiteList(
  String body,
  SiteChannel channel, {
  required int page,
  required Uri pageUrl,
}) {
  final document = html.parse(body);
  final rows = document.querySelectorAll(channel.template.item);
  if (rows.isEmpty) {
    // 第一期接的栏目都有内容；一条都认不出，要么改版了，要么拿回来的根本不是
    // 列表页（防护设备的验证页、跳转页）。不当成「这个栏目没有通知」。
    throw NewsFormatError(
        channel.id, '第 $page 页按「${channel.template.item}」一条也没找到（$pageUrl）');
  }
  final source = channel.source.key;
  final items = [
    for (final (index, row) in rows.indexed)
      _item(row, channel, source, pageUrl, '第 $page 页第 ${index + 1} 条'),
  ];
  final next = _next(document, channel.system, pageUrl, page);
  return NewsPage(items: items, hasMore: next != null, next: next);
}

/// 下一页的地址；这是最后一页时为 null。
///
/// 不读「共 n 页」一类的字样：各模板写法不一，翻页链接的形状却是建站系统定的。
Uri? _next(Document document, SiteSystem system, Uri pageUrl, int page) {
  switch (system) {
    case SiteSystem.gpowersoft:
      // 第 n 页是 index{n-1}.htm，下一页就是 index{n}.htm。页里有指向它的链接
      // 才算有下一页。
      final next = pageUrl.resolve('index$page.htm');
      final linked = document.querySelectorAll('a[href]').any((a) {
        final href = a.attributes['href']!.trim();
        return href.isNotEmpty && pageUrl.resolve(href).removeFragment() == next;
      });
      return linked ? next : null;
    case SiteSystem.vsb:
      // 翻页条是 VSB 自带的部件，各模板一样：最后一页的「下页」不是链接。
      final href = document.querySelector('.p_next a[href]')?.attributes['href']?.trim();
      return href == null || href.isEmpty ? null : pageUrl.resolve(href);
  }
}

NewsItem _item(
  Element row,
  SiteChannel channel,
  String source,
  Uri pageUrl,
  String where,
) {
  NewsFormatError fail(String what) => NewsFormatError(channel.id, '$where$what');

  final link = row.localName == 'a' ? row : row.querySelector('a[href]');
  final href = link?.attributes['href']?.trim();
  if (href == null || href.isEmpty) throw fail('没有链接');

  final titleElement = row.querySelector(channel.template.title);
  // 有的模板把日期括在标题末尾（文学院：「……公示（二） （2026-11-18）」），
  // 日期另有位置显示，从标题里去掉。
  final title = _text(titleElement).replaceFirst(_trailingDate, '');
  if (title.isEmpty) throw fail('按「${channel.template.title}」取不到标题');

  final dateText = [
    for (final selector in channel.template.date) _spacedText(row.querySelector(selector)),
  ].join(' ');
  final date = parseLooseDate(dateText);
  if (date == null) throw fail('的日期认不出：「$dateText」');

  return NewsItem(
    source: source,
    title: title,
    url: pageUrl.resolve(href),
    date: date,
  );
}

final _trailingDate =
    RegExp(r'\s*[（(]\s*\d{4}\D\d{1,2}\D\d{1,2}\s*[）)]$');

/// 元素的文字，连续空白压成一个空格。元素不存在返回空串。
String _text(Element? element) =>
    (element?.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();

/// 同 [_text]，但各段文字之间隔一个空格。日期常被拆进几个元素
/// （物理学院是 `<span>2026</span>11-20`），直接连起来成了「202611-20」，认不出。
/// 标题不这样取：中文标题里夹一个加粗的词，连上空格反而多出来。
String _spacedText(Element? element) {
  if (element == null) return '';
  final parts = <String>[];
  void walk(Node node) {
    if (node is Text) parts.add(node.text);
    for (final child in node.nodes) {
      walk(child);
    }
  }

  walk(element);
  return parts.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 从一段文字里认出年月日：依次取三组数字，年份四位。
///
/// 各模板的写法有 `2026-11-17`、`2026.11.20`、`2026年7月20日`、拼起来的
/// `2026-07 20`，都是「年 分隔 月 分隔 日」。认不出返回 null，由调用方报错。
DateTime? parseLooseDate(String text) {
  final match = RegExp(r'(\d{4})\D+(\d{1,2})\D+(\d{1,2})').firstMatch(text);
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime(year, month, day);
  // DateTime 会把 2 月 30 日悄悄滚成 3 月 2 日；滚了就说明认错了。
  if (date.year != year || date.month != month || date.day != day) return null;
  return date;
}
