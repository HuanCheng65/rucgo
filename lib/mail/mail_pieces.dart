/// 翻译用的：把一封信切成一段一段，译文回来再按段放回原来的版式里。
///
/// 发给模型的是文字，链接与加粗写成 `<x1>…</x1>`，网址、邮箱、图片写成 `<x2/>`。译文只当文字用，
/// 标签全部取自原信，模型写的 HTML 进不了页面。
library;

import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart';

import 'mail_client.dart';
import 'mail_text.dart';

/// 一封信切好以后的样子。
class MailParts {
  const MailParts({required this.pieces, this.html, this.text = const [], this.quoted = const []});

  /// 要译的，0 是主题。
  final List<MailPiece> pieces;

  /// 有版式的信：收拾过，要译的各段包在一层里，带着 `data-t="编号"`。只有字的为空，用 [text]。
  final String? html;

  /// 只有字的信：正文，与收起来的往来引用。
  final List<MailLines> text;
  final List<MailLines> quoted;

  /// [html] 换上译文，整屏看的时候用。
  String translated(Map<int, String> done) {
    final document = parse(html!);
    for (final e in document.querySelectorAll('[data-t]')) {
      final id = int.parse(e.attributes['data-t']!);
      if (done[id] case final text?) e.innerHtml = pieces[id].render(text, loose: true)!;
    }
    return document.outerHtml;
  }
}

/// 只有字的信里的一段。原文被断成几行的，[lines] 就有几行。
class MailLines {
  const MailLines(this.lines, this.piece);

  final List<String> lines;

  /// [MailPiece.id]，不用译的为空。
  final int? piece;
}

/// 要译的一段。
class MailPiece {
  MailPiece._(this.id, this.source, this._marks, [this._before = '', this._after = '']);

  final int id;

  /// 发给模型的。
  final String source;
  final List<_Mark> _marks;

  /// 整段外面套着的标签。
  final String _before;
  final String _after;

  /// 去掉标记的原文，认语言用。
  String get plain => source.replaceAll(_tag, ' ');

  /// 译文放回版式里。标记不齐、嵌套不对时返回空；[loose] 时尽量用，缺的链接与图片接在后面。
  String? render(String translated, {bool loose = false}) {
    final out = StringBuffer(_before);
    final open = <int>[];
    final used = <int>{};
    // 锁定的内容不取模型写的，跳到它的结束标记。
    int? skipping;
    var at = 0;
    void text(int end) {
      if (skipping == null) out.write(_escape(_plain(translated.substring(at, end))));
    }

    for (final m in _tag.allMatches(translated)) {
      text(m.start);
      at = m.end;
      final index = int.parse(m[2]!) - 1;
      final mark = _marks.elementAtOrNull(index);
      final closing = m[1]!.isNotEmpty;
      if (skipping != null) {
        if (closing && index == skipping) skipping = null;
        continue;
      }
      if (mark == null) {
        if (!loose) return null;
      } else if (mark.close == null) {
        if (closing) continue;
        if (!used.add(index)) {
          if (!loose) return null;
          continue;
        }
        out.write(mark.open);
        if (mark.locked && m[3]!.isEmpty && translated.contains('</x${index + 1}>', at)) skipping = index;
      } else if (closing) {
        if (open.lastOrNull == index) {
          out.write(mark.close);
          open.removeLast();
        } else if (!loose) {
          return null;
        }
      } else {
        if (!used.add(index)) {
          if (!loose) return null;
          continue;
        }
        out.write(mark.open);
        open.add(index);
      }
    }
    text(translated.length);
    if (!loose && (open.isNotEmpty || used.length != _marks.length)) return null;
    for (final i in open.reversed) {
      out.write(_marks[i].close);
    }
    for (final (i, m) in _marks.indexed) {
      if (m.close == null && !used.contains(i)) out.write(' ${m.open}');
    }
    out.write(_after);
    return '$out';
  }

  /// 译文只要文字，标题用。
  String words(String translated) => parseFragment(render(translated, loose: true)).text ?? '';
}

class _Mark {
  const _Mark(this.open, [this.close]) : locked = false;

  /// 模型看得到、改不了的文字。
  const _Mark.locked(this.open)
      : close = null,
        locked = true;

  final String open;

  /// 为空的是一整块，里面没有要译的字。
  final String? close;
  final bool locked;
}

final _tag = RegExp(r'<(/?)x(\d+)\s*(/?)>');
String _escape(String text) => const HtmlEscape(HtmlEscapeMode.element).convert(text);
String _attribute(String text) => const HtmlEscape(HtmlEscapeMode.attribute).convert(text);

/// 模型写的文字。别的标签与换行都去掉，转义写法还原。
String _plain(String text) => text
    .replaceAll(RegExp(r'</?(?:p|mail|br)\b[^<>]*>'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&');

final _letters = RegExp(r'\p{L}{2}', unicode: true);
final _address = RegExp(r'[\w.+-]+@[\w-]+(?:\.[\w-]+)+');
final _numericDate = RegExp(r'(?<![\d/.-])(\d{1,2})([/.-])(\d{1,2})\2\d{2,4}(?![\d/.-])');

/// 边走边写发给模型的文字，标记按出现的次序编号。
class _Writer {
  final _out = StringBuffer();
  final marks = <_Mark>[];

  void _atom(String html) {
    marks.add(_Mark(html));
    _out.write('<x${marks.length}/>');
  }

  /// [link] 时网址可以点。原信里的网址要不要能点由它自己定。
  void text(String value, {required bool link}) {
    final found = [
      ...mailUrls(value).map((m) => (m.start, m.end, 'url')),
      ..._address.allMatches(value).map((m) => (m.start, m.end, 'address')),
      // 02/05/2027 分不清月和日，模型会猜。月日都不超过 12 的锁住。
      for (final m in _numericDate.allMatches(value))
        if (int.parse(m[1]!) <= 12 && int.parse(m[3]!) <= 12 && m[1] != m[3]) (m.start, m.end, 'date'),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    var at = 0;
    for (final (start, end, kind) in found) {
      if (start < at) continue;
      _words(value.substring(at, start));
      final piece = value.substring(start, end);
      switch (kind) {
        case 'date':
          marks.add(_Mark.locked(_escape(piece)));
          _out.write('<x${marks.length}>$piece</x${marks.length}>');
        case 'url' when link:
          _atom('<a href="${_attribute(piece)}">${_escape(piece)}</a>');
        case _:
          _atom(_escape(piece));
      }
      at = end;
    }
    _words(value.substring(at));
  }

  /// 尖括号会被当成标记的才转义：转义得多了，模型会照着写进译文。
  void _words(String value) => _out.write(value.replaceAllMapped(RegExp(r'<(?=[/a-zA-Z])'), (_) => '&lt;'));

  void node(Node node) {
    if (node is Text) return text(node.text.replaceAll('\u00a0', ' ').replaceAll(RegExp(r'\s+'), ' '), link: false);
    if (node is! Element) return;
    final words = node.text.trim();
    if (words.isEmpty && node.querySelector('img,svg') == null && !const {'img', 'svg'}.contains(node.localName)) {
      if (node.text.isNotEmpty) _out.write(' ');
      return;
    }
    if (!_letters.hasMatch(words) || _wholeAddress(words)) return _atom(node.outerHtml);
    final (open, close, inside) = _peel(node);
    if (open.isEmpty) return inside.forEach(this.node);
    final index = marks.length;
    marks.add(_Mark(open, close));
    _out.write('<x${index + 1}>');
    inside.forEach(this.node);
    _out.write('</x${index + 1}>');
  }

  String get source => '$_out'.replaceAll(RegExp(r'\s+'), ' ').trim();
}

bool _wholeAddress(String words) =>
    !words.contains(' ') && (mailUrls(words).any((m) => m.start == 0 && m.end == words.length) || _address.stringMatch(words) == words);

const _emphasis = {'a', 'b', 'strong', 'em', 'i', 'u', 's', 'del', 'ins', 'code', 'mark', 'sub', 'sup', 'font', 'big', 'small'};
final _look = RegExp(r'color|weight|background|decoration|font-style', caseSensitive: false);

/// 一层套一层、里面只有一个元素的，算一层。看不出样子的 `span` 不算。
(String open, String close, List<Node> inside) _peel(Element element, {bool all = false}) {
  var open = '';
  var close = '';
  var e = element;
  while (true) {
    if (all || _emphasis.contains(e.localName) || _look.hasMatch(e.attributes['style'] ?? '')) {
      final shell = e.clone(false).outerHtml;
      final end = '</${e.localName}>';
      open += shell.substring(0, shell.length - end.length);
      close = '$end$close';
    }
    final inside = _solid(e.nodes);
    if (inside case [final Element only] when _letters.hasMatch(only.text) && !_wholeAddress(only.text.trim())) {
      e = only;
    } else {
      return (open, close, e.nodes.toList());
    }
  }
}

List<Node> _solid(Iterable<Node> nodes) =>
    [for (final n in nodes) if (n is Element || (n is Text && n.text.trim().isNotEmpty)) n];

/// [message] 切成段。[whole] 时照纯文字的样子切，引用的往来也不分开：回答里标出处用。
MailParts mailParts(MailMessage message, {bool whole = false}) {
  final pieces = <MailPiece>[];
  MailPiece? add(String text) {
    final w = _Writer()..text(text, link: true);
    if (!_letters.hasMatch(w.source.replaceAll(_tag, ' '))) return null;
    final piece = MailPiece._(pieces.length, w.source, w.marks);
    pieces.add(piece);
    return piece;
  }

  final subject = message.summary.subject;
  if (add(subject) == null) pieces.add(MailPiece._(0, subject, const []));
  if (message.html case final source? when !whole && isStyledHtml(source)) {
    final document = parse(cleanHtml(source));
    _cut(document.body!, pieces);
    return MailParts(pieces: pieces, html: document.outerHtml);
  }

  List<MailLines> cut(List<List<String>> paragraphs, {bool translate = true}) =>
      [for (final p in paragraphs) MailLines(p, translate ? add(p.join(' '))?.id : null)];
  final paragraphs = joinWrapped(message.text, message.plain);
  final quoted = whole ? '' : splitQuoted(message.text).quoted;
  if (quoted.isEmpty) return MailParts(pieces: pieces, text: cut(paragraphs));
  final lines = [for (final p in paragraphs) ...p];
  final from = lines.length - quoted.split('\n').where((l) => l.trim().isNotEmpty).length;
  // 断行接错了也不能把引用接进正文。
  final before = <List<String>>[];
  final after = <List<String>>[];
  var at = 0;
  for (final p in paragraphs) {
    final here = (from - at).clamp(0, p.length);
    if (here > 0) before.add(p.sublist(0, here));
    if (here < p.length) after.add(p.sublist(here));
    at += p.length;
  }
  final text = cut(before);
  // 之前的往来多半另有一封，不译；转发来的正是要看的。
  return MailParts(pieces: pieces, text: text, quoted: cut(after, translate: _forwarded.hasMatch(lines[from])));
}

final _forwarded = RegExp('forwarded|转发', caseSensitive: false);
final _item = RegExp(r'^(?:[-*•·>#|]|\(?\d{1,2}[.)、]|\(?[a-zA-Z][.)]\s)');

/// [text] 的各行按段分开。[plain] 是没收拾过的正文，用来认出哪些换行是为了排成窄列断开的。
///
/// 老式的纯文字邮件每行不超过七八十列。判断是不是断行：下一行的第一个词放不进上一行，就是写不下才换的。
/// 手工断的行没那么齐，留几列余地。
List<List<String>> joinWrapped(String text, String? plain) {
  final lines = [for (final l in text.split('\n')) if (l.trim().isNotEmpty) l.trimRight()];
  if (plain == null) return [for (final l in lines) [l]];
  // tidyText 去掉了空行，原文里的空行是分段的地方。
  final raw = plain.replaceAll(RegExp('[\u200b\u200c\u200d\ufeff]'), '').split(RegExp(r'\r\n|\r|\n'));
  final starts = <int>{};
  final widths = <int>[];
  var blank = true;
  for (final l in raw) {
    if (l.trim().isEmpty) {
      blank = true;
      continue;
    }
    if (blank) starts.add(widths.length);
    blank = false;
    widths.add(l.trimRight().length);
  }
  if (widths.length != lines.length) return [for (final l in lines) [l]];
  // 单独一行长网址不算；还有更长的整段，就说明不是按列断的。
  final prose = [for (final (i, w) in widths.indexed) if (lines[i].contains(' ')) w];
  final width = prose.fold(0, (a, b) => a > b ? a : b);
  final wrapped = width >= 55 && width <= 100;
  final out = <List<String>>[];
  for (final (i, l) in lines.indexed) {
    final joins = wrapped && !starts.contains(i) && !_item.hasMatch(l) && widths[i - 1] + 1 + l.split(' ').first.length > width - 8;
    joins ? out.last.add(l) : out.add([l]);
  }
  return out;
}

const _blocks = [
  'address', 'article', 'aside', 'blockquote', 'br', 'caption', 'center', 'dd', 'details', 'div', 'dl', 'dt', 'figcaption', //
  'figure', 'footer', 'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'hr', 'li', 'main', 'nav', 'ol', 'p', 'pre', //
  'section', 'summary', 'table', 'tbody', 'td', 'tfoot', 'th', 'thead', 'tr', 'ul',
];
final _hidden = RegExp(r'display\s*:\s*none', caseSensitive: false);
final _blockStyle = RegExp(r'display\s*:\s*(?:block|table|flex|inline-block)', caseSensitive: false);

/// 有版式的信：挨着的文字算一段，段里不含别的块。每段包一层，标上编号。
void _cut(Element body, List<MailPiece> pieces) {
  final blocks = _blocks.toSet();
  // 自己是块，或里面有块的。
  final broken = Set<Node>.identity();
  bool mark(Element e) {
    var is_ = blocks.contains(e.localName) || _blockStyle.hasMatch(e.attributes['style'] ?? '');
    for (final c in e.children) {
      if (mark(c)) is_ = true;
    }
    if (is_) broken.add(e);
    return is_;
  }

  void walk(Element e) {
    final nodes = e.nodes.toList();
    var run = <Node>[];
    void flush() {
      final group = _solid(run);
      final all = run;
      run = [];
      if (group.isEmpty || !group.any((n) => _letters.hasMatch(n.text ?? ''))) return;
      var before = '';
      var after = '';
      Iterable<Node> inside = group.length == 1 ? group : all;
      if (group case [final Element only] when !_wholeAddress(only.text.trim())) {
        // 整段套在一层里的（比如整行加粗），标签留在外面，不用模型管。
        final (open, close, rest) = _peel(only, all: true);
        (before, after, inside) = (open, close, rest);
      }
      final w = _Writer();
      inside.forEach(w.node);
      final source = w.source;
      if (!_letters.hasMatch(source.replaceAll(_tag, ' '))) return;
      final piece = MailPiece._(pieces.length, source, w.marks, before, after);
      pieces.add(piece);
      // 编号不直接写在原来的元素上：它可能有底色，变淡、淡入时会连底色一起变。
      final span = Element.tag('span')..attributes['data-t'] = '${piece.id}';
      if (!identical(e, body) && _solid(nodes).length == group.length) span.attributes['style'] = 'display:block';
      all.first.parentNode!.insertBefore(span, all.first);
      for (final n in all) {
        n.remove();
        span.append(n);
      }
    }

    for (final n in nodes) {
      if (n is Element && (const {'style', 'script', 'title', 'template'}.contains(n.localName) || _hidden.hasMatch(n.attributes['style'] ?? ''))) {
        flush();
      } else if (n is Element && broken.contains(n)) {
        flush();
        if (n.localName != 'br') walk(n);
      } else if (n is Element || n is Text) {
        run.add(n);
      }
    }
    flush();
  }

  body.children.forEach(mark);
  walk(body);
}
