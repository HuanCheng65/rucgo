/// 应用改过的学校正文（通知、活动介绍）：这段 HTML 会放进带着门户登录状态的网页里画，先去掉能执行、能联网的
/// 部分，只留排版。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

/// 连同里面的内容一起去掉的。
const _dropped = {
  'script',
  'style',
  'iframe',
  'frame',
  'frameset',
  'object',
  'embed',
  'applet',
  'link',
  'meta',
  'base',
  'template',
  'noscript',
  'svg',
  'math',
  'form',
  'input',
  'button',
  'select',
  'textarea',
  'title',
  'xmp',
  'plaintext',
  'noembed',
  'noframes',
  'portal',
};

const _tags = {
  'a',
  'abbr',
  'article',
  'b',
  'blockquote',
  'br',
  'caption',
  'center',
  'code',
  'col',
  'colgroup',
  'dd',
  'del',
  'div',
  'dl',
  'dt',
  'em',
  'figcaption',
  'figure',
  'font',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'i',
  'img',
  'ins',
  'li',
  'mark',
  'ol',
  'p',
  'pre',
  's',
  'section',
  'small',
  'span',
  'strike',
  'strong',
  'sub',
  'sup',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'tr',
  'u',
  'ul',
};

const _attributes = {
  'align',
  'alt',
  'border',
  'cellpadding',
  'cellspacing',
  'color',
  'colspan',
  'face',
  'height',
  'rowspan',
  'size',
  'start',
  'title',
  'type',
  'valign',
  'width',
};

/// [changed] 是应用交回的，[original] 是学校原来的。图片打开正文就会自己去取，只留原来就有的地址：新的地址能用来把
/// 数据带出去，或者用用户的登录状态访问门户。链接要用户点才打开，网页地址都行。
String safeSchoolHtml(String changed, String original) {
  if (changed == original) return original;
  final before = html.parseFragment(original);
  final images = {for (final e in before.querySelectorAll('img')) ?e.attributes['src']};
  final styles = {for (final e in before.querySelectorAll('[style]')) ?e.attributes['style']};
  final out = html.parseFragment(changed);

  void clean(Node parent) {
    for (final node in [...parent.nodes]) {
      if (node is Text) continue;
      if (node is! Element || _dropped.contains(node.localName)) {
        node.remove();
        continue;
      }
      clean(node);
      if (!_tags.contains(node.localName)) {
        // 认不出的标签（Word 粘出来的 o:p）只去掉壳。
        for (final child in [...node.nodes]) {
          parent.insertBefore(child..remove(), node);
        }
        node.remove();
        continue;
      }
      final kept = {
        for (final MapEntry(:key, :value) in node.attributes.entries)
          if (switch (key) {
            'href' => _link(value),
            'src' => node.localName == 'img' && images.contains(value),
            'style' => styles.contains(value) || !_loads.hasMatch(value),
            _ => _attributes.contains(key),
          })
            key: value,
      };
      node.attributes
        ..clear()
        ..addAll(kept);
      if (node.localName == 'img' && !kept.containsKey('src')) node.remove();
    }
  }

  clean(out);
  return out.outerHtml;
}

bool _link(String href) => switch (Uri.tryParse(href.trim())?.scheme) {
  'http' || 'https' || 'mailto' || 'tel' => true,
  // 相对地址。
  '' => true,
  _ => false,
};

/// 样式里会去取东西的写法，以及用转义、注释藏起来的。
final _loads = RegExp(r'url\s*\(|image\s*\(|image-set|expression|@import|\\|/\*', caseSensitive: false);
