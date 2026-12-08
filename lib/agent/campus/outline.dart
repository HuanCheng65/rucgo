/// 网页交给模型的样子：按 DOM 层级的缩进大纲，只做能还原的折叠。
///
/// 规则来自 `.handoff/campus/outline.js`（在浏览器里对真实页面跑过的参考实现），加上
/// 菜单折叠、折起来的菜单按链接集合去重、长列表留前 25 项。不猜哪块是什么栏目：猜错
/// 了模型无从知道，宁可给原始结构。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'lines.dart';
import 'session.dart';

/// 大纲里给链接、附件、块编号的口子，由工具接到对话的短编号表上。
abstract interface class OutlineRefs {
  /// 一个链接的编号：附件给 `f_`，其余给 `l_`。
  String link(Uri url, String text);

  /// 一块的编号：菜单 `mn_`，其余 `b_`。
  String block(String prefix, List<int> path, String label);

  /// 一张图的编号 `img_`。[label] 是说明文字或文件名，可能为空。
  String image(Uri url, String label);
}

const _blockTags = {
  'address', 'article', 'aside', 'blockquote', 'dd', 'div', 'dl', 'dt', 'fieldset', 'figcaption', 'figure', //
  'footer', 'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'hr', 'li', 'main', 'nav', 'ol', 'p', 'pre',
  'section', 'table', 'tbody', 'thead', 'tfoot', 'tr', 'td', 'th', 'ul', 'body', 'center',
};

const _inlineTags = {
  'span', 'strong', 'b', 'em', 'i', 'u', 'font', 'sub', 'sup', 'small', 'big', 'label', 'code', 's', 'strike', //
  'ins', 'del', 'mark', 'abbr', 'o:p',
};

/// 段首段尾的换行（`<br>` 写成的「 / 」）没有意义，只有换行的一段整个不要。
final _edgeBreaks = RegExp(r'^(/\s*)+|(\s*/)+$');

const _removed = 'script,style,noscript,iframe,svg,template,link,meta,object,embed';

final _hiddenStyle = RegExp(r'display\s*:\s*none|visibility\s*:\s*hidden', caseSensitive: false);
final _space = RegExp(r'\s+');
final _date = RegExp(r'(\d{4}[-./年])?\d{1,2}[-./月]\d{1,2}日?');

String clean(String s) => s.replaceAll(_space, ' ').trim();

/// 读一页 HTML：先取出 meta 与标题，再去掉不显示的东西。
CampusDocument parsePage(String source, Uri url) {
  final doc = html.parse(source);
  final meta = <String, String>{
    for (final m in doc.querySelectorAll('meta'))
      if (m.attributes['name'] case final String name when name.isNotEmpty) name: clean(m.attributes['content'] ?? ''),
  };
  final title = clean(doc.querySelector('title')?.text ?? '');
  for (final e in doc.querySelectorAll(_removed)) {
    e.remove();
  }
  for (final e in doc.querySelectorAll('[hidden],[aria-hidden=true]')) {
    e.remove();
  }
  for (final e in doc.querySelectorAll('[style]')) {
    if (_hiddenStyle.hasMatch(e.attributes['style']!)) e.remove();
  }
  return CampusDocument(url: url, document: doc, meta: meta, title: title);
}

/// 栏目首页常是一段脚本跳转（`window.location.href='zhyw/index.htm'`），正文几乎没有字。
/// 只认这种情况：页面上的字不到 40 个，脚本里有一句把 location 设成字面字符串。按
/// 浏览器类型才跳的（如本科生院首页跳手机版）是拼出来的地址，不认。
Uri? scriptRedirect(String source, Uri url) {
  final doc = html.parse(source);
  final scripts = [for (final s in doc.querySelectorAll('script')) s.text];
  for (final e in doc.querySelectorAll('script,style,noscript')) {
    e.remove();
  }
  final text = (doc.body?.text ?? '').replaceAll(_space, '');
  if (text.length >= 40) return null;
  final assign = RegExp(r'''location(?:\.href)?\s*=\s*(['"])([^'"]+)\1|location\.replace\(\s*(['"])([^'"]+)\3\s*\)''');
  for (final s in scripts) {
    final m = assign.firstMatch(s);
    if (m != null) return url.resolve(m[2] ?? m[4]!);
  }
  return null;
}

bool _isLink(Element e) {
  if (e.localName != 'a') return false;
  final href = e.attributes['href']?.trim() ?? '';
  return href.isNotEmpty && !href.startsWith('#') && !href.toLowerCase().startsWith('javascript');
}

const _attachmentExt = {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'zip', 'rar', '7z', 'wps', 'et'};

/// 附件：地址或链接文字以文档、压缩包的后缀结尾，或者是博达的附件下载地址。
bool isAttachment(Uri url, String text) {
  String ext(String s) {
    final dot = s.lastIndexOf('.');
    return dot < 0 ? '' : s.substring(dot + 1).toLowerCase().trim();
  }

  return _attachmentExt.contains(ext(url.path)) ||
      _attachmentExt.contains(ext(text)) ||
      url.path.endsWith('download.jsp') ||
      url.query.contains('DownloadAttachUrl');
}

/// 链接后面带的路径提示：本站的取最后两段，外站的取主机名，最后一段是长编号的不写。
String _hint(Uri url, Uri base) {
  if (url.host != base.host) return url.host;
  final path = url.path.replaceFirst(RegExp(r'(index\d*)?\.(s?html?|jsp)$'), '');
  final seg = path.split('/').where((s) => s.isNotEmpty).toList();
  if (seg.isNotEmpty && RegExp(r'^[0-9a-f]{20,}$|^\d{8,}').hasMatch(seg.last)) return '';
  return seg.skip(seg.length < 2 ? 0 : seg.length - 2).join('/');
}

/// 把一个元素写成大纲。
class Outliner {
  Outliner({required this.base, required this.refs, required this.fold, required this.rootPath});

  final Uri base;
  final OutlineRefs refs;

  /// 是否折叠（重复块、菜单、长列表）。scope 只看一块时不折叠。
  final bool fold;

  /// 要写的那个元素在文档里的位置（见 [elementAt]），块的编号按它记。
  final List<int> rootPath;

  /// 一个列表超过这么多项时只留前 [_keepItems] 项。
  static const _longList = 30;
  static const _keepItems = 25;

  /// 至少这么多个链接才可能是菜单。
  static const _menuLinks = 6;

  /// 折起来的两个菜单链接集合的相似度高于这个值就算同一个。
  static const _sameMenu = 0.8;

  final _seen = <String, Element>{};

  /// 正在写的那个元素：认装饰图时只看它里面的祖先，它外面的页面框架不算。
  Element? _root;
  final _menus = <(String, Set<String>)>[];
  final _hasBlock = Expando<bool>();

  List<TextLine> outline(Element root) {
    _root = root;
    final lines = _node(root, rootPath);
    if (lines.isEmpty) return lines;
    final min = lines.map((l) => l.depth).reduce((a, b) => a < b ? a : b);
    return [for (final l in lines) l.indent(-min)];
  }

  bool _blocky(Element e) => _hasBlock[e] ??= e.children.any((c) => _blockTags.contains(c.localName) || _blocky(c));

  Uri? _resolve(Element a) {
    try {
      return base.resolve(a.attributes['href']!.trim());
    } on FormatException {
      return null;
    }
  }

  String _linkLine(Element a, String text) {
    final url = _resolve(a);
    if (url == null) return text;
    final id = refs.link(url, text);
    final hint = _hint(url, base);
    return '[$text]($id${hint.isEmpty ? '' : ' $hint'})';
  }

  /// 一张图写成 `[图 img_3 说明 宽×高]`，能用 campus_read 读编号看图。说明取 alt、title，
  /// 没有就取文件名（长编号似的文件名不写）；宽高是页面上写明的。装饰性的图（见
  /// [_decorative]）不写。[inLink] 为真时不带方括号，免得和链接的方括号套在一起。
  String _image(Element img, {bool inLink = false}) {
    if (_decorative(img)) return '';
    // 整页大纲里链接上的图（轮播、图片入口）只是入口的样子，给编号只添乱：照旧只写 alt。
    if (fold && inLink) {
      final alt = clean(img.attributes['alt'] ?? '');
      return alt.isEmpty ? '' : ' 图 $alt ';
    }
    // 懒加载的图 src 里是占位图，真图在 data-original、data-src 里。
    final src = (img.attributes['data-original'] ?? img.attributes['data-src'] ?? img.attributes['src'] ?? '').trim();
    final alt = clean(img.attributes['alt'] ?? img.attributes['title'] ?? '');
    // 富文本编辑器常把图直接写成 data: 地址，照样给编号，读的时候不用下载。
    Uri? url;
    if (src.isNotEmpty) {
      try {
        url = base.resolve(src);
      } on FormatException {
        url = null;
      }
    }
    if (url == null) return alt.isEmpty ? '' : (inLink ? ' 图 $alt ' : ' [图 $alt] ');
    final file = url.scheme == 'data' ? '' : url.pathSegments.lastOrNull?.replaceFirst(RegExp(r'\.\w+$'), '') ?? '';
    final label = alt.isNotEmpty ? alt : (RegExp(r'^[0-9a-fA-F_]{16,}$|^\d{8,}').hasMatch(file) ? '' : file);
    final id = refs.image(url, label);
    final w = _pixels(img, 'width');
    final h = _pixels(img, 'height');
    final text = ['图 $id', if (label.isNotEmpty) label, if (w != null && h != null) '$w×$h'].join(' ');
    return inLink ? ' $text ' : ' [$text] ';
  }

  /// 小于这么多像素（页面上写明的宽或高）的图当作图标。
  static const _iconSize = 50;

  /// 页面框架上的类名、编号：页眉、页脚、导航、标志。只认整个词或词头（`header`、
  /// `headerBg`、`foot-link`、`fd-logo`），不认 `topic` 这种碰巧以它开头的词。
  static final _chrome = RegExp(r'^(header|head|footer|foot|fd|nav|navbar|menu|logo|top|topbar)([-_A-Z0-9]|$)');

  /// 文件名里带这些的是标志、图标、二维码。
  static final _chromeFile = RegExp(r'logo|icon|qrcode|erweima', caseSensitive: false);

  /// 装饰性的图：写明了很小的尺寸（图标、分隔线），文件名一看就是标志、图标、二维码，
  /// 或者在导航、页眉、页脚里。
  bool _decorative(Element img) {
    final w = _pixels(img, 'width');
    final h = _pixels(img, 'height');
    if ((w != null && w < _iconSize) || (h != null && h < _iconSize)) return true;
    final src = img.attributes['src'] ?? '';
    if (_chromeFile.hasMatch(src.split('/').last)) return true;
    for (Element? p = img.parent; p != null; p = p.parent) {
      if (const {'nav', 'header', 'footer'}.contains(p.localName)) return true;
      if ([...p.classes, if (p.id.isNotEmpty) p.id].any(_chrome.hasMatch)) return true;
      if (identical(p, _root)) break;
    }
    return false;
  }

  /// 页面上写明的宽或高（属性或行内样式里的 px），没写为空。
  static int? _pixels(Element img, String side) {
    final attr = img.attributes[side]?.trim();
    if (attr != null && RegExp(r'^\d+(px)?$').hasMatch(attr)) return int.parse(attr.replaceAll('px', ''));
    final style = img.attributes['style'] ?? '';
    final m = RegExp('(?:^|[;\\s])$side\\s*:\\s*(\\d+)px').firstMatch(style);
    return m == null ? null : int.parse(m[1]!);
  }

  String _inline(Element el, {bool inLink = false}) {
    final b = StringBuffer();
    for (final n in el.nodes) {
      if (n is Text) {
        b.write(n.text);
      } else if (n is Element) {
        if (_isLink(n)) {
          final t = clean(_inline(n, inLink: true));
          if (t.isNotEmpty) b.write(' ${_linkLine(n, t)} ');
        } else if (n.localName == 'img') {
          b.write(_image(n, inLink: inLink));
        } else if (n.localName == 'br') {
          b.write(' / ');
        } else if (_inlineTags.contains(n.localName)) {
          // 行内的排版标签不加空格：Word 转来的正文常把一个词拆进好几个 span（「202」「5」），
          // 加了空格就成了「202 5 年」。
          b.write(_inline(n, inLink: inLink));
        } else {
          b.write(' ${_inline(n, inLink: inLink)} ');
        }
      }
    }
    return b.toString();
  }

  List<TextLine> _node(Element el, List<int> path) {
    final tag = el.localName ?? '';
    // 和段落并列的图（不在哪一段文字里）单独一行。
    if (tag == 'img') {
      final t = clean(_image(el));
      return t.isEmpty ? const [] : [TextLine(t)];
    }
    if (_isLink(el)) {
      final t = clean(_inline(el, inLink: true));
      return t.isEmpty ? const [] : [TextLine(_linkLine(el, t))];
    }
    if (!_blocky(el)) {
      final t = clean(_inline(el)).replaceAll(_edgeBreaks, '');
      if (t.isEmpty) return const [];
      final prefix = switch (tag) {
        'h1' => '# ',
        'h2' => '## ',
        'h3' || 'h4' || 'h5' || 'h6' => '### ',
        'li' => '- ',
        _ => '',
      };
      return [TextLine('$prefix$t')];
    }
    if (tag == 'tr') {
      final cells = [for (final c in el.children) clean(_inline(c))].where((c) => c.isNotEmpty).toList();
      return cells.isEmpty ? const [] : [TextLine('| ${cells.join(' | ')} |')];
    }
    if (fold && tag != 'body') {
      final sig = clean(el.text);
      if (sig.length > 60) {
        final key = sig.length > 400 ? sig.substring(0, 400) : sig;
        final prev = _seen[key];
        if (prev != null && !_isAncestor(prev, el)) return const [TextLine('（和前面一块重复，略）')];
        if (prev == null) _seen[key] = el;
      }
      if (_menu(el, path) case final TextLine line) return [line];
    }
    final kids = <List<TextLine>>[];
    for (final (i, c) in el.children.indexed) {
      final r = _node(c, [...path, i]);
      if (r.isNotEmpty) kids.add(r);
    }
    if (kids.isEmpty) return const [];
    final own = clean([for (final n in el.nodes) if (n is Text) n.text].join(' '));
    final label = const {'nav': '[导航]', 'footer': '[页脚]', 'header': '[页眉]', 'form': '[表单]'}[tag] ?? '';
    if (kids.length == 1 && label.isEmpty && own.isEmpty) return _table(tag, kids.single);
    var shown = kids;
    var more = 0;
    if (fold && kids.length > _longList) {
      shown = kids.sublist(0, _keepItems);
      more = kids.length - _keepItems;
    }
    final out = <TextLine>[];
    final head = label.isNotEmpty ? label : own;
    if (head.isNotEmpty) out.add(TextLine(head));
    for (final k in shown) {
      for (final l in k) {
        out.add(l.indent(1));
      }
    }
    if (more > 0) {
      final id = refs.block('b', path, '长列表');
      out.add(TextLine('…还有 $more 项（展开 $id）', depth: 1));
    }
    return _table(tag, out);
  }

  /// 表格里的每一行记下表头（第一行），find 命中某行时带上它。
  static List<TextLine> _table(String tag, List<TextLine> lines) {
    if (tag != 'table') return lines;
    final rows = lines.where((l) => l.text.startsWith('| ')).toList();
    if (rows.length < 2) return lines;
    final header = rows.first.text;
    return [for (final l in lines) l.text.startsWith('| ') ? TextLine(l.text, depth: l.depth, header: header) : l];
  }

  static bool _isAncestor(Element a, Element b) {
    for (Element? p = b.parent; p != null; p = p.parent) {
      if (identical(p, a)) return true;
    }
    return false;
  }

  /// 链接多、链接文字短、几乎没有别的字、没有日期的一块，折成一行。
  TextLine? _menu(Element el, List<int> path) {
    final links = [
      for (final a in el.querySelectorAll('a'))
        if (_isLink(a) && clean(a.text).isNotEmpty) a,
    ];
    if (links.length < _menuLinks) return null;
    final texts = [for (final a in links) clean(a.text)];
    final linkChars = texts.fold<int>(0, (n, t) => n + t.replaceAll(_space, '').length);
    if (linkChars / links.length > 8) return null;
    final all = el.text.replaceAll(_space, '');
    if (all.length - linkChars > (all.length * 0.2).clamp(20, double.infinity)) return null;
    if (_date.hasMatch(el.text)) return null;
    final hrefs = {for (final a in links) if (_resolve(a) case final Uri u) CampusSession.key(u)};
    for (final (id, other) in _menus) {
      final union = hrefs.union(other).length;
      if (union > 0 && hrefs.intersection(other).length / union > _sameMenu) {
        return TextLine('（菜单，和 $id 基本相同，略）');
      }
    }
    final names = texts.take(8).join('、');
    final id = refs.block('mn', path, '菜单：${texts.take(3).join('、')}');
    _menus.add((id, hrefs));
    return TextLine('[菜单 ${links.length} 个链接：$names${links.length > 8 ? '…' : ''}](展开 $id)');
  }
}

/// 按 [path] 找回清理过的文档里的那一块。找不到（页面变了）为空。
Element? elementAt(Document doc, List<int> path) {
  Element? e = doc.body;
  for (final i in path) {
    if (e == null || i >= e.children.length) return null;
    e = e.children[i];
  }
  return e;
}

/// 元素在文档里的位置，见 [elementAt]。
List<int> pathOf(Element e) {
  final path = <int>[];
  for (Element? c = e; c != null && c.localName != 'body'; c = c.parent) {
    final parent = c.parent;
    if (parent == null) break;
    path.insert(0, parent.children.indexOf(c));
  }
  return path;
}

/// 元素的简短描述，如 `div.content`、`div#vsb_content`。
String describeElement(Element e) {
  final id = e.id.isEmpty ? '' : '#${e.id}';
  final cls = e.classes.isEmpty ? '' : '.${e.classes.join('.')}';
  return '${e.localName}$id$cls';
}

// ---------------------------------------------------------------------------
// 正文
// ---------------------------------------------------------------------------

/// 文章页的正文与标题、日期、栏目。
class Article {
  const Article({
    required this.content,
    required this.title,
    required this.date,
    required this.column,
    required this.guessed,
    required this.alternatives,
  });

  final Element content;
  final String? title;
  final String? date;
  final String? column;

  /// 正文块是按字数猜的（没有系统标记），结果里要写明取的是哪一块。
  final bool guessed;

  /// 猜的时候其他够格的候选块，模型取错了可以用 scope 换。
  final List<Element> alternatives;
}

/// 文章页有没有系统标记：博达的正文块，或 Gpowersoft 文章页的 ArticleTitle。
bool hasArticleMarker(CampusDocument page) =>
    page.meta.containsKey('ArticleTitle') || _vsbContent(page.document) != null;

Element? _vsbContent(Document doc) =>
    doc.querySelector('[id^=vsb_content]') ?? doc.querySelector('.v_news_content');

/// 取正文：先认系统标记，都没有时取文字最多、链接文字占比低的那一块。一块都不够格为空。
Article? findArticle(CampusDocument page) {
  final doc = page.document;
  final body = doc.body;
  if (body == null) return null;
  final vsb = _vsbContent(doc);
  final title = page.meta['ArticleTitle'] ?? _heading(doc) ?? _siteTitle(page.title);
  final column = page.meta['ColumnName'];
  var date = page.meta['PubDate'];
  if (vsb != null) {
    return Article(
      content: vsb,
      title: title,
      date: date ?? _dateNear(body, title),
      column: column,
      guessed: false,
      alternatives: const [],
    );
  }
  final scores = <Element, int>{};
  int score(Element e) => scores[e] ??= _score(e);
  final candidates = [
    for (final e in body.querySelectorAll('div,td,article,section,main,p,ul,table'))
      if (score(e) >= 80 && !_inPageFooter(e, body)) e,
  ]..sort((a, b) => score(b).compareTo(score(a)));
  if (candidates.isEmpty) return null;
  var best = candidates.first;
  // 往里收：有一个子块几乎包含了全部正文时取那个子块，免得把页眉页脚一起带上。
  while (true) {
    final inner = best.children.where((c) => score(c) >= score(best) * 0.85).firstOrNull;
    if (inner == null) break;
    best = inner;
  }
  final alternatives = <Element>[];
  for (final c in candidates) {
    if (alternatives.length == 2) break;
    if (identical(c, best) || Outliner._isAncestor(c, best) || Outliner._isAncestor(best, c)) continue;
    if (alternatives.any((a) => Outliner._isAncestor(a, c) || Outliner._isAncestor(c, a))) continue;
    alternatives.add(c);
  }
  date ??= _dateNear(body, title);
  return Article(content: best, title: title, date: date, column: column, guessed: true, alternatives: alternatives);
}

/// 一块的正文分量：总字数减去链接文字，链接文字占三成以上的不算。正文里的大图也算
/// 分量：有的通知（校历、放假安排）正文就是一张图加一行出处，只数字数会输给页脚。
/// 写成网址本身的链接（「原文地址：https://…」）是正文里的字，不当导航算。
int _score(Element e) {
  var all = 0;
  var links = 0;
  var images = 0;
  void walk(Element el, bool inLink) {
    for (final n in el.nodes) {
      if (n is Text) {
        final len = n.text.replaceAll(_space, '').length;
        all += len;
        if (inLink) links += len;
      } else if (n is Element) {
        if (_isPageFooter(n)) continue;
        if (n.localName == 'img' && !inLink && _contentImage(n)) images += _imageWeight;
        // 写成网址本身的链接是正文里的字。
        final link = n.localName == 'a' && !_urlText.hasMatch(n.text.replaceAll(_space, ''));
        walk(n, inLink || link);
      }
    }
  }

  walk(e, false);
  if (all == 0) return images;
  if (links / all >= 0.3) return 0;
  return all - links + images;
}

/// 一张大图在 [_score] 里抵多少字。
const _imageWeight = 200;

final _urlText = RegExp(r'^(https?://|www\.)\S+$', caseSensitive: false);

/// 像正文配图的图：页面上写明的宽高至少有一边到 300 像素，文件名不像标志、图标、
/// 二维码。没写宽高的不算，免得把栏目页的图标算进去。链接里的图（入口、轮播）由调用方排除。
bool _contentImage(Element img) {
  final w = Outliner._pixels(img, 'width');
  final h = Outliner._pixels(img, 'height');
  if ((w ?? 0) < 300 && (h ?? 0) < 300) return false;
  return !Outliner._chromeFile.hasMatch((img.attributes['src'] ?? '').split('/').last);
}

/// 在页脚里（`<footer>` 或类名、编号是 footer、foot 开头）的块不当正文候选，算字数时
/// 也不算页脚里的字：页脚常有一大段地址、电话、版权，比只有一张图的正文字还多。
bool _inPageFooter(Element e, Element body) {
  for (Element? p = e; p != null && !identical(p, body); p = p.parent) {
    if (_isPageFooter(p)) return true;
  }
  return false;
}

bool _isPageFooter(Element e) =>
    e.localName == 'footer' || [...e.classes, if (e.id.isNotEmpty) e.id].any(_footerName.hasMatch);

final _footerName = RegExp(r'^(footer|foot)([-_A-Z0-9]|$)');

String? _heading(Document doc) {
  final h = doc.querySelector('h1');
  final t = h == null ? '' : clean(h.text);
  return t.isEmpty ? null : t;
}

/// `<title>` 常是「文章标题-站名」，去掉站名。
String? _siteTitle(String title) {
  if (title.isEmpty) return null;
  final cut = title.lastIndexOf(RegExp(r'[-_|]'));
  return cut > 4 ? title.substring(0, cut).trim() : title;
}

/// 标题之后出现的第一个日期。
String? _dateNear(Element body, String? title) {
  final text = clean(body.text);
  final from = title == null ? -1 : text.indexOf(title);
  if (from < 0) return null;
  final m = RegExp(r'(20\d{2})[-年/.](\d{1,2})[-月/.](\d{1,2})').firstMatch(text.substring(from));
  return m?[0];
}
