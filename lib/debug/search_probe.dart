import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

/// 测试用，不进正式版：从搜索引擎的结果页里取出标题、网址和摘要。
class ProbeHit {
  const ProbeHit(this.title, this.url, this.snippet);

  final String title;
  final Uri url;
  final String snippet;
}

/// 一页的结果。[verify] 表示搜索引擎要求验证，这时不重试，也不绕过。
class ProbePage {
  const ProbePage({required this.title, required this.hits, required this.verify, required this.text});

  final String title;
  final List<ProbeHit> hits;
  final bool verify;

  /// 页面开头的文字。取不到结果时用来判断打开的是什么页。
  final String text;
}

/// 搜索引擎自己的占位与推荐，不是网页结果。
const _notPages = {'nourl.ubs.baidu.com', 'ikan.baidu.com', 'tv.360kan.com'};

/// 手机版把网址写在 `data-log` 里，单双引号都有。
final _loggedUrl = RegExp(r'''['"]mu['"]\s*:\s*['"]([^'"]+)''');

/// 一条结果在页面里的位置和它的网址。
typedef _Box = ({Element box, String? url});

ProbePage readBaidu(Uri at, String source) => _read(at, source, (page) => [
  for (final box in page.querySelectorAll('[mu], .c-result[data-log]'))
    (box: box, url: box.attributes['mu'] ?? _loggedUrl.firstMatch(box.attributes['data-log'] ?? '')?.group(1)),
]);

ProbePage readBing(Uri at, String source) => _read(at, source, (page) => [
  for (final box in page.querySelectorAll('li.b_algo')) (box: box, url: box.querySelector('h2 a')?.attributes['href']),
]);

/// 360 的 `href` 是它自己的跳转地址，原网址在 `data-mdurl`；没有这一项的是图片、问答等推荐。
ProbePage read360(Uri at, String source) => _read(at, source, (page) => [
  for (final box in page.querySelectorAll('li.res-list'))
    (box: box, url: box.querySelector('h3 a')?.attributes['data-mdurl']),
]);

ProbePage _read(Uri at, String source, List<_Box> Function(Document page) boxes) {
  final page = html.parse(source);
  for (final e in page.querySelectorAll('script, style, noscript')) {
    e.remove();
  }
  final title = page.querySelector('title')?.text.trim() ?? '';
  final hits = <ProbeHit>[];
  final seen = <String>{};
  for (final (:box, url: raw) in boxes(page)) {
    final url = raw == null ? null : Uri.tryParse(raw.replaceAll(r'\/', '/'));
    if (url == null || !url.isScheme('http') && !url.isScheme('https')) continue;
    if (_notPages.contains(url.host) || url.host.endsWith('.recommend_list.baidu.com')) continue;
    final name = _plain((box.querySelector('h2, h3') ?? box.querySelector('[class*="title"]'))?.text ?? '');
    if (name.isEmpty || !seen.add('$url')) continue;
    hits.add(ProbeHit(name, url, _cut(_plain(box.text).replaceFirst(name, '').trim(), 80)));
  }
  final verify = const ['wappass.', 'seccaptcha', 'qcaptcha.'].any(at.host.startsWith) || title.contains('验证');
  return ProbePage(title: title, hits: hits, verify: verify, text: _cut(_plain(page.body?.text ?? ''), 120));
}

String _plain(String text) => const LineSplitter().convert(text).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();

String _cut(String text, int length) => text.length <= length ? text : '${text.substring(0, length)}…';
