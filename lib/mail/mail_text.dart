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
String htmlToText(String source) {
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
    if (name == 'a') {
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
