/// 邮件正文里的文字：HTML 换成纯文字，去掉多余的空行。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

const _blocks = {
  'address', 'article', 'blockquote', 'dd', 'div', 'dl', 'dt', 'footer', 'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', //
  'header', 'hr', 'li', 'ol', 'p', 'pre', 'section', 'table', 'tr', 'ul',
};
const _skipped = {'head', 'script', 'style', 'title', 'template'};

/// HTML 正文换成纯文字：一个块级元素一段，链接的网址写在文字后面。
/// [links] 为假时不写网址。
String htmlToText(String source, {bool links = true}) {
  final out = StringBuffer();
  void walk(Node node) {
    if (node is Text) {
      // 网页里的换行与连续空白只算一个空格；不换行空格保留成普通空格。
      out.write(node.text.replaceAll('\u00a0', ' ').replaceAll(RegExp(r'[ \t\r\n]+'), ' '));
      return;
    }
    if (node is! Element) return;
    final name = node.localName;
    if (_skipped.contains(name)) return;
    if (name == 'br') {
      out.write('\n');
      return;
    }
    final block = _blocks.contains(name);
    if (block) out.write('\n');
    if (name == 'li') out.write('- ');
    node.nodes.forEach(walk);
    if (name == 'td' || name == 'th') out.write('  ');
    if (links && name == 'a') {
      final href = node.attributes['href']?.trim() ?? '';
      if (href.startsWith('http') && !node.text.contains(href)) out.write('（$href）');
    }
    if (block) out.write('\n');
  }

  final document = html.parse(source);
  (document.body ?? document.documentElement)?.nodes.forEach(walk);
  return tidyText('$out');
}

/// 一行一段：去掉行尾空白与看不见的占位字符，空行全部去掉。
String tidyText(String text) => [
      for (final line in text.replaceAll(RegExp('[\u200b\u200c\u200d\ufeff]'), '').split(RegExp(r'\r\n|\r|\n')))
        if (line.trim() case final t when t.isNotEmpty) t,
    ].join('\n');

/// 换成纯文字会丢东西的正文：有图、有排版用的表格、有底色。只有字的照纯文字显示，跟随应用的
/// 字号与深浅色。
bool isStyledHtml(String source) {
  final body = html.parse(source).body;
  if (body == null) return false;
  if (body.querySelectorAll('img').any((i) => !isTrackingImage(i))) return true;
  if (body.querySelectorAll('table').any((t) => t.querySelectorAll('td, th').length > 1)) return true;
  return body.querySelectorAll('[bgcolor], [background], [style*="background"]').any((e) {
    final style = e.attributes['style']?.toLowerCase() ?? '';
    final color = e.attributes['bgcolor']?.toLowerCase() ??
        RegExp(r'background(?:-color)?\s*:\s*([^;]+)').firstMatch(style)?[1]?.trim() ??
        '';
    return !const {'', '#fff', '#ffffff', 'white', 'transparent', 'none', 'initial', 'inherit', 'rgb(255, 255, 255)', 'rgb(255,255,255)'}
        .contains(color);
  });
}

/// 一两个像素大的图：只用来告诉发件人信被打开了。
bool isTrackingImage(Element image) {
  bool tiny(String side) {
    final given = image.attributes[side] ??
        RegExp('(?:^|[;\\s])$side\\s*:\\s*([0-9.]+)px').firstMatch(image.attributes['style'] ?? '')?[1];
    final size = double.tryParse(given ?? '');
    return size != null && size <= 2;
  }

  return tiny('width') || tiny('height');
}

/// 按原样显示之前先收拾一遍：去掉脚本、内嵌页面、表单与记录打开次数的小图。
String cleanHtml(String source) {
  final doc = html.parse(source);
  for (final e in doc.querySelectorAll('script,iframe,frame,object,embed,base,link,meta,noscript,audio,video')) {
    e.remove();
  }
  for (final e in doc.querySelectorAll('img').toList()) {
    if (isTrackingImage(e)) e.remove();
  }
  // 页面里它多高 iframe 就多高，按窗口高度算的尺寸会越撑越高。
  String unscreened(String css) => css.replaceAll(RegExp(r'\b[\d.]+[sld]?vh\b', caseSensitive: false), 'auto');
  for (final e in doc.querySelectorAll('[style*="vh"]')) {
    e.attributes['style'] = unscreened(e.attributes['style']!);
  }
  final styles = [for (final s in doc.querySelectorAll('style')) '<style>${unscreened(s.text)}</style>'].join();
  final body = doc.body;
  final attributes = [
    for (final name in const ['style', 'bgcolor'])
      if (body?.attributes[name] case final value?) '$name="${value.replaceAll('"', '&quot;')}"',
  ].join(' ');
  for (final s in body?.querySelectorAll('style').toList() ?? const <Element>[]) {
    s.remove();
  }
  return '<!DOCTYPE html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width, initial-scale=1">'
      '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src https: http: data:; style-src \'unsafe-inline\'; form-action \'none\'">'
      '<style>html{background:#fff;color:#161413;font:15px/1.6 sans-serif;-webkit-text-size-adjust:100%}'
      'body{margin:0;padding:0;overflow-wrap:break-word}img{max-width:100%!important;height:auto!important}</style>'
      '$styles</head><body $attributes>${body?.innerHtml ?? ''}</body></html>';
}

final _quoteStart = RegExp(
  r'^\s*(-{2,}\s*(原始邮件|原邮件|转发的邮件|Original Message|回复的原邮件|Forwarded message)\s*-{2,}|'
  r'On .{6,120} wrote:|在 ?.{6,80}(写道|写到)[：:])\s*$|^>.*',
  caseSensitive: false,
);

/// 把正文与它后面引用的往来分开。整封都是引用的不分。
({String text, String quoted}) splitQuoted(String text) {
  final lines = text.split('\n');
  final at = lines.indexWhere(_quoteStart.hasMatch);
  if (at <= 0) return (text: text, quoted: '');
  // 逐行的 > 后面又有正文，是穿插着答的，不收。
  if (lines[at].startsWith('>') && lines.skip(at).any((l) => l.trim().isNotEmpty && !l.startsWith('>'))) {
    return (text: text, quoted: '');
  }
  final before = lines.take(at).join('\n').trimRight();
  return before.trim().isEmpty ? (text: text, quoted: '') : (text: before, quoted: lines.skip(at).join('\n').trim());
}

final _url = RegExp(r'https?://[A-Za-z0-9\-._~:/?#\[\]@!$&()*+,;=%]+');

/// [text] 里的网址各在哪里。句末的标点不算。
Iterable<({int start, int end})> mailUrls(String text) sync* {
  for (final m in _url.allMatches(text)) {
    final link = m[0]!.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
    if (Uri.tryParse(link)?.host.isNotEmpty ?? false) yield (start: m.start, end: m.start + link.length);
  }
}
