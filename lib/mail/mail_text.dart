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
