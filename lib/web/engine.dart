import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../agent/campus/outline.dart' show clean;

/// 一次搜索要什么。
class WebQuery {
  const WebQuery(this.text, {this.site, this.since});

  final String text;

  /// 只搜这个网站，如 `arxiv.org`。
  final String? site;

  /// 只要这一天以后的。
  final DateTime? since;

  /// 交给搜索引擎的关键词。`site:` 的写法各家相同。
  String get words => site == null ? text : '$text site:$site';
}

/// 一条搜索结果。
class WebHit {
  const WebHit({required this.url, required this.title, required this.site, this.snippet = '', this.date});

  final Uri url;
  final String title;

  /// 网页所在的主机名。[url] 是搜索引擎自己的跳转地址时，仍是目标网站的。
  final String site;
  final String snippet;
  final DateTime? date;
}

/// 从一家搜索引擎的结果页里读到的内容。
class EnginePage {
  const EnginePage(this.hits, {this.verify = false});

  final List<WebHit> hits;

  /// 搜索引擎要求验证。这时不重试，也不绕过。
  final bool verify;
}

/// 一家搜索引擎：结果页的地址，和怎么从结果页里读出结果。
///
/// 加一家就写一个子类，登记到 `webEngines`。
abstract class WebEngine {
  const WebEngine();

  /// 设置与日志里用的编号。
  String get id;

  /// 给用户看的名称。
  String get name;

  /// 备用的只在其他几家结果太少时才查。
  bool get spare => false;

  /// 合并时它的名次占多少分量。
  double weight(WebQuery query);

  Uri address(WebQuery query, DateTime today);

  /// 一条结果的选择器。见到它就不用再等整页加载完。
  String get result;

  /// 结果页里的每一条，从上到下。
  Iterable<WebHit?> read(Document page, Uri at);

  /// 停在 [at] 的这一页是不是要求验证。
  bool asksToVerify(Document page, Uri at);

  EnginePage parse(Uri at, String source, DateTime today) {
    final page = html.parse(source);
    for (final e in page.querySelectorAll('script, style, noscript')) {
      e.remove();
    }
    if (asksToVerify(page, at)) return const EnginePage([], verify: true);
    return EnginePage([for (final hit in read(page, at).nonNulls) _dated(hit, today)]);
  }
}

/// 关键词里有没有汉字。
bool hasChinese(String text) => RegExp(r'[\u4e00-\u9fff]').hasMatch(text);

/// 能打开的网页地址，否则为空。
Uri? webAddress(String? raw) {
  final url = raw == null ? null : Uri.tryParse(raw.trim());
  if (url == null || url.host.isEmpty || !(url.isScheme('http') || url.isScheme('https'))) return null;
  return url;
}

/// 用标题、网址和摘要组成一条结果；标题或网址读不出时为空。
WebHit? hitOf({required Element? title, required Uri? url, required Element? snippet, String? site}) {
  final name = clean(title?.text ?? '');
  if (name.isEmpty || url == null) return null;
  final text = clean(snippet?.text ?? '');
  return WebHit(url: url, title: name, site: (site ?? url.host).toLowerCase(), snippet: text);
}

final _leadingDate = RegExp(r'^(\d{4})\s*[年/.-]\s*(\d{1,2})\s*[月/.-]\s*(\d{1,2})\s*日?\s*[-—–·:：]*\s*');
final _leadingDays = RegExp(r'^(\d{1,3})\s*天前\s*[-—–·:：]*\s*');

/// 各家都把日期写在摘要最前面：取出来单放，摘要里去掉。
WebHit _dated(WebHit hit, DateTime today) {
  DateTime? date;
  RegExpMatch? match = _leadingDate.firstMatch(hit.snippet);
  if (match != null) {
    final (year, month, day) = (int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
    final parsed = DateTime(year, month, day);
    // 2026 年 13 月会被算成次年 1 月，这种不是日期。
    if (parsed.month == month && parsed.day == day) date = parsed;
  } else {
    match = _leadingDays.firstMatch(hit.snippet);
    if (match != null) date = DateTime(today.year, today.month, today.day - int.parse(match[1]!));
  }
  if (date == null) return hit;
  return WebHit(
    url: hit.url,
    title: hit.title,
    site: hit.site,
    snippet: hit.snippet.substring(match!.end),
    date: date,
  );
}
