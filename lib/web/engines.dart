/// 各家搜索引擎的适配。选择器按 2026-12-25 打开的手机版结果页写，电脑版的也认：网站给
/// 哪一版由它自己决定。
library;

import 'dart:convert';

import 'package:html/dom.dart';

import '../agent/campus/outline.dart' show clean;
import 'engine.dart';

const webEngines = <WebEngine>[BingEngine(), BaiduEngine(), GoogleEngine(), SogouEngine(), So360Engine()];

/// 必应。官网、论文和英文技术文档靠前。
class BingEngine extends WebEngine {
  const BingEngine();

  @override
  String get id => 'bing';

  @override
  String get name => '必应';

  @override
  double weight(WebQuery query) => 1;

  @override
  Uri address(WebQuery query, DateTime today) => Uri.https('www.bing.com', '/search', {
    'q': query.words,
    'mkt': 'zh-CN',
    if (query.since case final DateTime since) 'filters': 'ex1:"ez5_${_days(since)}_${_days(today)}"',
  });

  /// 时间范围用 1970 年以来的天数表示。
  static int _days(DateTime day) =>
      DateTime.utc(day.year, day.month, day.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

  @override
  String get result => 'li.b_algo';

  /// 手机版的标题在链接里面（`a > h2`），电脑版的链接在标题里面（`h2 > a`）。
  @override
  Iterable<WebHit?> read(Document page, Uri at) sync* {
    for (final box in page.querySelectorAll(result)) {
      final link = box.querySelector('.b_algoheader a, h2 a');
      yield hitOf(title: box.querySelector('h2'), url: webAddress(link?.attributes['href']), snippet: box.querySelector('p'));
    }
  }

  @override
  bool asksToVerify(Document page, Uri at) =>
      page.querySelector('li.b_algo') == null && page.querySelector('#b_captcha, .captcha, iframe[src*="challenge"]') != null;
}

/// 百度。各校官网的中文通知多，英文技术问题差。
class BaiduEngine extends WebEngine {
  const BaiduEngine();

  @override
  String get id => 'baidu';

  @override
  String get name => '百度';

  @override
  double weight(WebQuery query) => hasChinese(query.text) ? 0.9 : 0.3;

  @override
  Uri address(WebQuery query, DateTime today) => Uri.https('www.baidu.com', '/s', {
    'wd': query.words,
    if (query.since case final DateTime since)
      'gpc': 'stf=${_seconds(since)},${_seconds(today.add(const Duration(days: 1)))}|stftype=1',
  });

  static int _seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;

  /// 百度自己的占位、推荐与小程序，不是网页。
  static const _own = {
    'nourl.ubs.baidu.com',
    'ikan.baidu.com',
    'lightapp.baidu.com',
    'aistudy.baidu.com',
    'haokan.baidu.com',
    'www.baidu.com',
    'm.baidu.com',
  };

  @override
  String get result => '#content_left .c-container[mu], .c-result[data-log]';

  /// 原网址：电脑版在 `mu`，手机版在 `data-log` 这段 JSON 里。
  static Uri? _address(Element box) {
    if (box.attributes['mu'] case final String mu) return webAddress(mu);
    try {
      final log = jsonDecode(box.attributes['data-log'] ?? '');
      return log is Map && log['mu'] is String ? webAddress(log['mu'] as String) : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Iterable<WebHit?> read(Document page, Uri at) sync* {
    for (final box in page.querySelectorAll(result)) {
      final url = _address(box);
      if (url == null || _own.contains(url.host) || url.host.endsWith('.recommend_list.baidu.com')) continue;
      // 百度用户发的动态。
      if (url.host == 'mbd.baidu.com' && url.path.contains('dtlanding')) continue;
      final title = box.querySelector('h3');
      // 标题前的「官方」等标记。
      for (final tag in title?.querySelectorAll('.cos-tag') ?? const <Element>[]) {
        tag.remove();
      }
      final name = clean(title?.text ?? '');
      // 摘要的类名每次改版都变，取整块文字，再去掉开头的标题。
      final text = clean((box.querySelector('[class*="summary-text"]') ?? box).text);
      if (name.isEmpty) continue;
      yield WebHit(
        url: url,
        title: name,
        site: url.host.toLowerCase(),
        snippet: (text.startsWith(name) ? text.substring(name.length) : text).trim(),
      );
    }
  }

  @override
  bool asksToVerify(Document page, Uri at) =>
      at.host.startsWith('wappass.') || at.host.startsWith('seccaptcha') || _pageTitle(page).contains('安全验证');
}

/// Google。结果好，但手机的网络不一定连得上。
class GoogleEngine extends WebEngine {
  const GoogleEngine();

  @override
  String get id => 'google';

  @override
  String get name => 'Google';

  @override
  double weight(WebQuery query) => 1;

  @override
  Uri address(WebQuery query, DateTime today) => Uri.https('www.google.com', '/search', {
    'q': query.words,
    'hl': 'zh-CN',
    if (query.since case final DateTime since) 'tbs': 'cdr:1,cd_min:${since.month}/${since.day}/${since.year}',
  });

  /// 链接里的标题：电脑版是 `h3`，手机版是 `role="heading"`。
  static const _title = 'h3, [role="heading"]';

  @override
  String get result => 'a h3, a [role="heading"]';

  @override
  Iterable<WebHit?> read(Document page, Uri at) sync* {
    for (final link in page.querySelectorAll('a[href]')) {
      final title = link.querySelector(_title);
      if (title == null) continue;
      final url = _target(webAddress(at.resolve(link.attributes['href']!).toString()));
      if (url == null) continue;
      final hit = hitOf(title: title, url: url, snippet: null, site: _site(link, url));
      if (hit == null) continue;
      yield WebHit(url: hit.url, title: hit.title, site: hit.site, snippet: _snippet(link, title));
    }
  }

  /// 有的网络会被转到各地的域名，如 `www.google.com.hk`。
  static bool _isGoogle(Uri url) => RegExp(r'(^|\.)google\.(com?\.)?[a-z]{2,3}$').hasMatch(url.host);

  /// 结果的地址有三种：直接是原网址；`/url?q=原网址`；`/goto?url=编码`，编码解不开，
  /// 留着，读这一页时跟着跳转走。Google 自己的其他链接不是结果。
  static Uri? _target(Uri? url) {
    if (url == null || !_isGoogle(url)) return url;
    if (url.path == '/url') return webAddress(url.queryParameters['q'] ?? url.queryParameters['url']);
    return url.path == '/goto' ? url : null;
  }

  /// 地址是跳转时，从标题下面写的网址（`https://cet.neea.edu.cn › html1`）取网站。
  static String? _site(Element link, Uri url) {
    if (!_isGoogle(url)) return null;
    final shown = clean(link.querySelector('cite, [role="text"]')?.text ?? '').split(RegExp(r'[\s›]')).first;
    return webAddress(shown)?.host ?? webAddress('https://$shown')?.host;
  }

  /// 摘要没有稳定的类名：从标题往外找到只含这一条结果的最大一块，取标题链接以外的文字。
  String _snippet(Element link, Element title) {
    Element box = link;
    for (var i = 0; i < 8; i++) {
      final parent = box.parent;
      if (parent == null || parent.localName == 'body' || parent.querySelectorAll(result).length != 1) break;
      box = parent;
    }
    final copy = box.clone(true);
    for (final e in copy.querySelectorAll('a, h1, h2, h3, cite, [role="heading"]')) {
      e.remove();
    }
    return clean(copy.text);
  }

  @override
  bool asksToVerify(Document page, Uri at) =>
      at.host == 'sorry.google.com' || at.path.startsWith('/sorry') || page.querySelector('#captcha-form') != null;
}

/// 搜狗。中文网页多，手机版结果还写着发布日期。
class SogouEngine extends WebEngine {
  const SogouEngine();

  @override
  String get id => 'sogou';

  @override
  String get name => '搜狗';

  @override
  double weight(WebQuery query) => hasChinese(query.text) ? 0.8 : 0.3;

  /// 时间范围只有一天、一周、一月、一年几档，取能盖住 [WebQuery.since] 的最小一档。
  @override
  Uri address(WebQuery query, DateTime today) {
    final range = switch (query.since) {
      null => null,
      final DateTime since => switch (today.difference(since).inDays) {
        <= 1 => 'inttime_day',
        <= 7 => 'inttime_week',
        <= 30 => 'inttime_month',
        <= 365 => 'inttime_year',
        _ => null,
      },
    };
    return Uri.https('www.sogou.com', '/web', {
      'query': query.words,
      if (range != null) ...{'s_from': range, 'tsn': '1'},
    });
  }

  @override
  String get result => '[id^="sogou_vr_"] a[href*="pcurl="], .vrwrap h3 a, .rb h3 a';

  @override
  Iterable<WebHit?> read(Document page, Uri at) sync* {
    // 手机版：跳转地址的参数里带着原网址。标题有的在链接里面，有的在外面。
    for (final box in page.querySelectorAll('[id^="sogou_vr_"]')) {
      final title = box.querySelector('h3');
      final link = title?.querySelector('a[href*="pcurl="]') ?? (title?.parent?.localName == 'a' ? title?.parent : null);
      final url = webAddress(_parameter(link?.attributes['href'], 'pcurl'));
      if (title == null || url == null || _own.contains(url.host)) continue;
      final hit = hitOf(title: title, url: url, snippet: box.querySelector('.click-sugg-content, p'));
      if (hit == null) continue;
      final date = _date.firstMatch(box.querySelector('[class*="footer__saPartLeft"]')?.text ?? '');
      yield WebHit(
        url: hit.url,
        title: hit.title,
        site: hit.site,
        snippet: hit.snippet,
        date: date == null ? null : DateTime.tryParse(date[0]!),
      );
    }
    for (final box in page.querySelectorAll('.vrwrap, .rb')) {
      final link = box.querySelector('h3 a[href]');
      if (link == null) continue;
      // `href` 多是搜狗的跳转地址，原网址在 `data-url`；没有时留着跳转地址，读的时候跟着走。
      final original = webAddress(box.querySelector('[data-url]')?.attributes['data-url']);
      final url = original ?? webAddress(at.resolve(link.attributes['href']!).toString());
      if (url == null || (_isSogou(url) && url.path != '/link')) continue;
      yield hitOf(
        title: link,
        url: url,
        site: _isSogou(url) ? clean(box.querySelector('cite')?.text ?? '').split(RegExp(r'[\s›/-]')).first : null,
        snippet: box.querySelector('.space-txt, .attribute-centent, .ft'),
      );
    }
  }

  static final _date = RegExp(r'\d{4}-\d{2}-\d{2}');

  /// 搜狗自己的搜索页，不是结果。
  static const _own = {'www.sogou.com', 'm.sogou.com', 'pic.sogou.com', 'v.sogou.com'};

  static String? _parameter(String? href, String name) {
    final raw = href == null ? null : RegExp('[?&]$name=([^&]+)').firstMatch(href)?[1];
    if (raw == null) return null;
    try {
      return Uri.decodeComponent(raw);
    } on ArgumentError {
      return null;
    }
  }

  static bool _isSogou(Uri url) => url.host == 'sogou.com' || url.host.endsWith('.sogou.com');

  @override
  bool asksToVerify(Document page, Uri at) => at.path.startsWith('/captcha') || at.path.startsWith('/antispider');
}

/// 360 搜索。商业网站和转载多，只作备用。
class So360Engine extends WebEngine {
  const So360Engine();

  @override
  String get id => 'so360';

  @override
  String get name => '360 搜索';

  @override
  bool get spare => true;

  @override
  double weight(WebQuery query) => 0.4;

  /// 时间范围只有一天、一周、一月、一年几档，取能盖住 [WebQuery.since] 的最小一档。
  @override
  Uri address(WebQuery query, DateTime today) => Uri.https('www.so.com', '/s', {
    'q': query.words,
    if (query.since case final DateTime since)
      'adv_t': ?switch (today.difference(since).inDays) {
        <= 1 => 'd',
        <= 7 => 'w',
        <= 30 => 'm',
        <= 365 => 'y',
        _ => null,
      },
  });

  @override
  String get result => 'li.res-list h3 a, [data-pcurl] h3';

  @override
  Iterable<WebHit?> read(Document page, Uri at) sync* {
    // 手机版：原网址在 `data-pcurl`。
    for (final box in page.querySelectorAll('[data-pcurl]')) {
      final url = webAddress(box.attributes['data-pcurl']);
      // 360 自己拼的 AI 回答，不是网页。
      if (url?.host == 'ai.so.com') continue;
      yield hitOf(title: box.querySelector('h3'), url: url, snippet: box.querySelector('.summary'));
    }
    for (final box in page.querySelectorAll('li.res-list')) {
      final link = box.querySelector('h3 a');
      // `href` 是 360 的跳转地址，原网址在 `data-mdurl`；没有这一项的是图片、问答等推荐。
      yield hitOf(
        title: link,
        url: webAddress(link?.attributes['data-mdurl']),
        snippet: box.querySelector('.res-desc, .res-list-summary'),
      );
    }
  }

  @override
  bool asksToVerify(Document page, Uri at) => at.host.startsWith('qcaptcha.') || _pageTitle(page).contains('验证');
}

String _pageTitle(Document page) => page.querySelector('title')?.text ?? '';
