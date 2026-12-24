import 'dart:convert';

import 'package:html/parser.dart' as html;

/// 测试用，不进正式版：从百度的结果页里取出标题、网址和摘要。
class ProbeHit {
  const ProbeHit(this.title, this.url, this.snippet);

  final String title;
  final Uri url;
  final String snippet;
}

/// 一页的结果。[verify] 表示百度要求验证，这时不重试，也不绕过。
class ProbePage {
  const ProbePage({required this.title, required this.hits, required this.verify, required this.text});

  final String title;
  final List<ProbeHit> hits;
  final bool verify;

  /// 页面开头的文字。取不到结果时用来判断打开的是什么页。
  final String text;
}

/// 百度自己的占位与推荐，不是网页结果。
const _notPages = {'nourl.ubs.baidu.com', 'ikan.baidu.com'};

/// 手机版把网址写在 `data-log` 里，单双引号都有。
final _loggedUrl = RegExp(r'''['"]mu['"]\s*:\s*['"]([^'"]+)''');

ProbePage readBaidu(Uri at, String source) {
  final page = html.parse(source);
  for (final e in page.querySelectorAll('script, style, noscript')) {
    e.remove();
  }
  final title = page.querySelector('title')?.text.trim() ?? '';
  final hits = <ProbeHit>[];
  final seen = <String>{};
  for (final box in page.querySelectorAll('[mu], .c-result[data-log]')) {
    final raw = box.attributes['mu'] ?? _loggedUrl.firstMatch(box.attributes['data-log'] ?? '')?.group(1);
    final url = raw == null ? null : Uri.tryParse(raw.replaceAll(r'\/', '/'));
    if (url == null || !url.isScheme('http') && !url.isScheme('https')) continue;
    if (_notPages.contains(url.host) || url.host.endsWith('.recommend_list.baidu.com')) continue;
    final name = _plain((box.querySelector('h3') ?? box.querySelector('[class*="title"]'))?.text ?? '');
    if (name.isEmpty || !seen.add('$url')) continue;
    hits.add(ProbeHit(name, url, _cut(_plain(box.text).replaceFirst(name, '').trim(), 80)));
  }
  final verify = at.host.startsWith('wappass.') || title.contains('安全验证');
  return ProbePage(title: title, hits: hits, verify: verify, text: _cut(_plain(page.body?.text ?? ''), 120));
}

String _plain(String text) => const LineSplitter().convert(text).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();

String _cut(String text, int length) => text.length <= length ? text : '${text.substring(0, length)}…';
