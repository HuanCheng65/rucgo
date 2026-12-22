/// 迷你应用里 querySelector 用的 CSS 选择器：自己解析、自己匹配，作用在 package:html 的树上。
///
/// html 包自带的匹配只做了一部分（nth-child 不认 odd/even/An+B，没有 nth-of-type、:is、:has），
/// csslib 也解析不了 `:not(.a, .b)` 这类里面再套一组选择器的写法，所以这里照 Selectors Level 4
/// 写了常用的那部分。不认识的写法一律报 [SelectorSyntaxError]，不悄悄当成匹配不到。
library;

import 'package:html/dom.dart';

/// 选择器写错或用了不支持的写法。消息直接给应用看。
class SelectorSyntaxError implements Exception {
  SelectorSyntaxError(this.selector, this.message);

  final String selector;
  final String message;

  @override
  String toString() => "'$selector' 不是能用的选择器：$message";
}

/// 一组用逗号隔开的选择器。
class SelectorList {
  SelectorList._(this._items);

  final List<_Complex> _items;

  static final _cache = <String, SelectorList>{};

  /// 解析；同一个写法只解析一次。
  static SelectorList parse(String source) {
    final hit = _cache[source];
    if (hit != null) return hit;
    final list = _Parser(source).parseTop();
    if (_cache.length > 256) _cache.clear();
    return _cache[source] = list;
  }

  /// [el] 是否匹配其中任一个。[scope] 是 `:scope` 指的元素，不给时就是文档的根元素。
  bool matches(Element el, {Element? scope}) {
    for (final c in _items) {
      if (_matchComplex(el, c, c.compounds.length - 1, scope, null)) return true;
    }
    return false;
  }

  /// [root] 之下（不含它自己）按文档顺序找匹配的元素。[first] 时找到一个就停。
  List<Element> query(Node root, {bool first = false, Element? scope}) {
    final out = <Element>[];
    final stack = <Node>[...root.nodes.reversed];
    while (stack.isNotEmpty) {
      final n = stack.removeLast();
      if (n is! Element) continue;
      if (matches(n, scope: scope)) {
        out.add(n);
        if (first) break;
      }
      for (var i = n.nodes.length - 1; i >= 0; i--) {
        stack.add(n.nodes[i]);
      }
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// 结构

/// 一串用组合符连起来的复合选择器；`:has()` 里的相对选择器另有开头的组合符 [leading]。
class _Complex {
  _Complex(this.compounds, this.combinators, this.leading);

  final List<_Compound> compounds;

  /// combinators[i] 连着 compounds[i] 和 compounds[i + 1]：' '、'>'、'+'、'~'。
  final List<String> combinators;
  final String? leading;
}

class _Compound {
  _Compound(this.type, this.parts);

  /// 标签名（小写）；null 是任意。
  final String? type;
  final List<_Part> parts;
}

sealed class _Part {}

class _Id extends _Part {
  _Id(this.name);
  final String name;
}

class _Class extends _Part {
  _Class(this.name);
  final String name;
}

class _Attr extends _Part {
  _Attr(this.name, this.op, this.value, this.ignoreCase);
  final String name;

  /// null 是只看有没有这个属性。
  final String? op;
  final String value;
  final bool ignoreCase;
}

class _Pseudo extends _Part {
  _Pseudo(this.name);
  final String name;
}

/// nth-child 一类：第 a·n + b 个（从 1 数）。
class _Nth extends _Part {
  _Nth(this.name, this.a, this.b, this.of);
  final String name;
  final int a;
  final int b;
  final SelectorList? of;
}

/// :not / :is / :where。
class _Nested extends _Part {
  _Nested(this.name, this.list);
  final String name;
  final SelectorList list;
}

class _Has extends _Part {
  _Has(this.list);
  final SelectorList list;
}

// ---------------------------------------------------------------------------
// 解析

const _plainPseudos = {
  'first-child', 'last-child', 'only-child', 'first-of-type', 'last-of-type', 'only-of-type', //
  'empty', 'root', 'scope', 'checked', 'disabled', 'enabled', 'link', 'any-link', 'required', 'optional',
};

/// 浏览器认、但解析出来的网页上永远不成立的状态。
const _neverPseudos = {
  'hover', 'focus', 'active', 'visited', 'focus-within', 'focus-visible', 'target', 'target-within', //
  'playing', 'paused', 'autofill', 'placeholder-shown', 'invalid', 'user-invalid', 'popover-open', 'modal',
  'fullscreen', 'open', 'closed', 'defined',
};

class _Parser {
  _Parser(this.source);

  final String source;
  int i = 0;

  Never _fail(String message) => throw SelectorSyntaxError(source, message);

  bool get _end => i >= source.length;
  String get _ch => source[i];

  void _ws() {
    while (!_end && _isWs(source.codeUnitAt(i))) {
      i++;
    }
  }

  static bool _isWs(int c) => c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0c || c == 0x0d;

  SelectorList parseTop() {
    final list = _list(relative: false);
    _ws();
    if (!_end) _fail('第 ${i + 1} 个字符「$_ch」看不懂');
    return list;
  }

  /// 逗号隔开的一组；遇到 ')' 或结尾停下，不吃掉 ')'。
  SelectorList _list({required bool relative}) {
    final items = <_Complex>[];
    while (true) {
      _ws();
      items.add(_complex(relative: relative));
      _ws();
      if (!_end && _ch == ',') {
        i++;
        continue;
      }
      break;
    }
    return SelectorList._(items);
  }

  _Complex _complex({required bool relative}) {
    String? leading;
    if (relative) {
      if (!_end && '>+~'.contains(_ch)) {
        leading = _ch;
        i++;
        _ws();
      } else {
        leading = ' ';
      }
    }
    final compounds = [_compound()];
    final combinators = <String>[];
    while (true) {
      final start = i;
      _ws();
      final sawSpace = i > start;
      if (_end || _ch == ',' || _ch == ')') {
        break;
      }
      if ('>+~'.contains(_ch)) {
        combinators.add(_ch);
        i++;
        _ws();
      } else if (sawSpace) {
        combinators.add(' ');
      } else {
        _fail('第 ${i + 1} 个字符「$_ch」看不懂');
      }
      compounds.add(_compound());
    }
    return _Complex(compounds, combinators, leading);
  }

  _Compound _compound() {
    if (_end) _fail('写到一半就结束了');
    String? type;
    var any = false;
    if (_ch == '*') {
      i++;
      any = true;
    } else if (_identStart()) {
      type = _ident().toLowerCase();
    }
    if (!_end && _ch == '|') _fail('不支持命名空间');
    final parts = <_Part>[];
    while (!_end) {
      final c = _ch;
      if (c == '#') {
        i++;
        if (_end || !_nameChar(source.codeUnitAt(i)) && _ch != r'\') _fail('# 后面要跟 id');
        parts.add(_Id(_ident(allowDigitStart: true)));
      } else if (c == '.') {
        i++;
        if (!_identStart()) _fail('. 后面要跟 class 名');
        parts.add(_Class(_ident()));
      } else if (c == '[') {
        parts.add(_attr());
      } else if (c == ':') {
        parts.add(_pseudo());
      } else {
        break;
      }
    }
    if (type == null && !any && parts.isEmpty) {
      _fail(_end ? '写到一半就结束了' : '第 ${i + 1} 个字符「$_ch」看不懂');
    }
    return _Compound(type, parts);
  }

  _Attr _attr() {
    i++; // [
    _ws();
    if (!_identStart()) _fail('[ 后面要跟属性名');
    final name = _ident().toLowerCase();
    _ws();
    if (_end) _fail('[ 没有配对的 ]');
    if (_ch == ']') {
      i++;
      return _Attr(name, null, '', false);
    }
    String op;
    if (_ch == '=') {
      op = '=';
      i++;
    } else if ('~|^\$*'.contains(_ch) && i + 1 < source.length && source[i + 1] == '=') {
      op = _ch;
      i += 2;
    } else {
      _fail('属性选择器里「$_ch」看不懂');
    }
    _ws();
    if (_end) _fail('[ 没有配对的 ]');
    final value = (_ch == '"' || _ch == "'") ? _string() : (_identStart() ? _ident() : _fail('属性值要加引号'));
    _ws();
    var ignoreCase = false;
    if (!_end && (_ch == 'i' || _ch == 'I' || _ch == 's' || _ch == 'S')) {
      ignoreCase = _ch.toLowerCase() == 'i';
      i++;
      _ws();
    }
    if (_end || _ch != ']') _fail('[ 没有配对的 ]');
    i++;
    return _Attr(name, op, value, ignoreCase);
  }

  _Part _pseudo() {
    i++; // :
    if (!_end && _ch == ':') _fail('不支持伪元素（::${_peekIdent()}），它们不是网页里的元素');
    if (!_identStart()) _fail(': 后面要跟伪类名');
    final name = _ident().toLowerCase();
    if (_end || _ch != '(') {
      if (_plainPseudos.contains(name) || _neverPseudos.contains(name)) return _Pseudo(name);
      if (const {'before', 'after', 'first-line', 'first-letter'}.contains(name)) {
        _fail('不支持伪元素（:$name），它们不是网页里的元素');
      }
      _fail('不支持 :$name');
    }
    i++; // (
    final _Part part;
    switch (name) {
      case 'not' || 'is' || 'where' || 'matches':
        final list = _list(relative: false);
        part = _Nested(name == 'matches' ? 'is' : name, list);
      case 'has':
        part = _Has(_list(relative: true));
      case 'nth-child' || 'nth-last-child' || 'nth-of-type' || 'nth-last-of-type':
        part = _nth(name);
      default:
        _fail('不支持 :$name()');
    }
    _ws();
    if (_end || _ch != ')') _fail(':$name( 没有配对的 )');
    i++;
    return part;
  }

  _Nth _nth(String name) {
    _ws();
    final start = i;
    while (!_end && _ch != ')' && !(_isWs(source.codeUnitAt(i)) && _restStartsWithOf())) {
      i++;
    }
    final (a, b) = _anb(source.substring(start, i).trim().toLowerCase().replaceAll(RegExp(r'\s+'), ''));
    _ws();
    SelectorList? of;
    if (!_end && _ch != ')') {
      if (!name.endsWith('child') || !source.startsWith(RegExp('of', caseSensitive: false), i)) {
        _fail(':$name() 里「${source.substring(i)}」看不懂');
      }
      i += 2; // of
      of = _list(relative: false);
    }
    return _Nth(name, a, b, of);
  }

  bool _restStartsWithOf() {
    final m = RegExp(r'\s+of\s', caseSensitive: false).matchAsPrefix(source, i);
    return m != null;
  }

  (int, int) _anb(String t) {
    if (t == 'odd') return (2, 1);
    if (t == 'even') return (2, 0);
    final plain = RegExp(r'^[+-]?\d+$');
    if (plain.hasMatch(t)) return (0, int.parse(t));
    final m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(t);
    if (m == null) _fail('「$t」不是 An+B 的写法');
    final rawA = m.group(1)!;
    final a = switch (rawA) { '' || '+' => 1, '-' => -1, _ => int.parse(rawA) };
    final b = m.group(2) == null ? 0 : int.parse(m.group(2)!);
    return (a, b);
  }

  String _string() {
    final quote = _ch;
    i++;
    final out = StringBuffer();
    while (true) {
      if (_end) _fail('引号没有配对');
      final c = _ch;
      if (c == quote) {
        i++;
        return out.toString();
      }
      if (c == r'\') {
        i++;
        if (_end) _fail('引号没有配对');
        if (_ch == '\n') {
          i++;
          continue;
        }
        out.write(_escape());
        continue;
      }
      out.write(c);
      i++;
    }
  }

  static bool _nameChar(int c) =>
      (c >= 0x61 && c <= 0x7a) ||
      (c >= 0x41 && c <= 0x5a) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x2d ||
      c == 0x5f ||
      c >= 0x80;

  bool _identStart() {
    if (_end) return false;
    final c = source.codeUnitAt(i);
    if (c == 0x5c) return true; // \
    if (c == 0x2d) {
      // -x、--x、-\ 都算
      if (i + 1 >= source.length) return false;
      final d = source.codeUnitAt(i + 1);
      return d == 0x2d || d == 0x5c || (_nameChar(d) && !(d >= 0x30 && d <= 0x39));
    }
    return _nameChar(c) && !(c >= 0x30 && c <= 0x39);
  }

  String _peekIdent() {
    final save = i;
    final s = _identStart() ? _ident() : '';
    i = save;
    return s;
  }

  String _ident({bool allowDigitStart = false}) {
    final out = StringBuffer();
    while (!_end) {
      final c = source.codeUnitAt(i);
      if (c == 0x5c) {
        i++;
        if (_end) _fail('最后的 \\ 后面少了字符');
        out.write(_escape());
      } else if (_nameChar(c)) {
        out.writeCharCode(c);
        i++;
      } else {
        break;
      }
    }
    return out.toString();
  }

  /// `\` 之后：十六进制码点（后面可带一个空白）或原样一个字符。
  String _escape() {
    final hex = RegExp(r'[0-9a-fA-F]{1,6}').matchAsPrefix(source, i);
    if (hex != null) {
      i = hex.end;
      if (!_end && _isWs(source.codeUnitAt(i))) i++;
      final code = int.parse(hex.group(0)!, radix: 16);
      return String.fromCharCode(code == 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff) ? 0xfffd : code);
    }
    final c = source.codeUnitAt(i);
    final len = (c >= 0xd800 && c <= 0xdbff && i + 1 < source.length) ? 2 : 1;
    final s = source.substring(i, i + len);
    i += len;
    return s;
  }
}

// ---------------------------------------------------------------------------
// 匹配

/// 从右往左配：先配 compounds[idx]，再按组合符往左找。[anchor] 是 `:has()` 的主元素，
/// 相对选择器最左边那节要和它按 leading 的关系连上。
bool _matchComplex(Element el, _Complex c, int idx, Element? scope, Element? anchor) {
  if (!_matchCompound(el, c.compounds[idx], scope)) return false;
  if (idx == 0) {
    if (anchor == null) return true;
    return switch (c.leading) {
      '>' => el.parent == anchor,
      '+' => el.previousElementSibling == anchor,
      '~' => _precededBy(el, anchor),
      _ => _isAncestor(anchor, el),
    };
  }
  switch (c.combinators[idx - 1]) {
    case ' ':
      for (var p = el.parent; p != null; p = p.parent) {
        if (_matchComplex(p, c, idx - 1, scope, anchor)) return true;
      }
      return false;
    case '>':
      final p = el.parent;
      return p != null && _matchComplex(p, c, idx - 1, scope, anchor);
    case '+':
      final s = el.previousElementSibling;
      return s != null && _matchComplex(s, c, idx - 1, scope, anchor);
    default: // ~
      for (var s = el.previousElementSibling; s != null; s = s.previousElementSibling) {
        if (_matchComplex(s, c, idx - 1, scope, anchor)) return true;
      }
      return false;
  }
}

bool _isAncestor(Element a, Element el) {
  for (var p = el.parent; p != null; p = p.parent) {
    if (p == a) return true;
  }
  return false;
}

bool _precededBy(Element el, Element other) {
  for (var s = el.previousElementSibling; s != null; s = s.previousElementSibling) {
    if (s == other) return true;
  }
  return false;
}

bool _matchCompound(Element el, _Compound c, Element? scope) {
  if (c.type != null && (el.localName ?? '').toLowerCase() != c.type) return false;
  for (final p in c.parts) {
    if (!_matchPart(el, p, scope)) return false;
  }
  return true;
}

String? attributeOf(Element el, String lowerName) {
  final direct = el.attributes[lowerName];
  if (direct != null) return direct;
  for (final e in el.attributes.entries) {
    if (e.key.toString().toLowerCase() == lowerName) return e.value;
  }
  return null;
}

final _asciiWs = RegExp(r'[ \t\n\f\r]+');

List<String> _tokens(String s) => s.split(_asciiWs).where((t) => t.isNotEmpty).toList();

bool _matchPart(Element el, _Part p, Element? scope) {
  switch (p) {
    case _Id(:final name):
      return attributeOf(el, 'id') == name;
    case _Class(:final name):
      final v = attributeOf(el, 'class');
      return v != null && _tokens(v).contains(name);
    case _Attr():
      return _matchAttr(el, p);
    case _Pseudo(:final name):
      return _matchPseudo(el, name, scope);
    case _Nth():
      return _matchNth(el, p, scope);
    case _Nested(:final name, :final list):
      final hit = list.matches(el, scope: scope);
      return name == 'not' ? !hit : hit;
    case _Has(:final list):
      return _matchHas(el, list, scope);
  }
}

bool _matchAttr(Element el, _Attr a) {
  var v = attributeOf(el, a.name);
  if (v == null) return false;
  if (a.op == null) return true;
  var want = a.value;
  if (a.ignoreCase) {
    v = v.toLowerCase();
    want = want.toLowerCase();
  }
  return switch (a.op) {
    '=' => v == want,
    '~' => want.isNotEmpty && !want.contains(_asciiWs) && _tokens(v).contains(want),
    '|' => v == want || v.startsWith('$want-'),
    '^' => want.isNotEmpty && v.startsWith(want),
    r'$' => want.isNotEmpty && v.endsWith(want),
    _ => want.isNotEmpty && v.contains(want),
  };
}

const _formControls = {'button', 'input', 'select', 'textarea', 'optgroup', 'option', 'fieldset'};

bool _matchPseudo(Element el, String name, Element? scope) {
  final tag = el.localName;
  switch (name) {
    case 'first-child':
      return el.previousElementSibling == null;
    case 'last-child':
      return el.nextElementSibling == null;
    case 'only-child':
      return el.previousElementSibling == null && el.nextElementSibling == null;
    case 'first-of-type':
      return _typeIndex(el, fromEnd: false) == 1;
    case 'last-of-type':
      return _typeIndex(el, fromEnd: true) == 1;
    case 'only-of-type':
      return _typeIndex(el, fromEnd: false) == 1 && _typeIndex(el, fromEnd: true) == 1;
    case 'empty':
      for (final n in el.nodes) {
        if (n is Element || (n is Text && n.data.isNotEmpty)) return false;
      }
      return true;
    case 'root':
      return el.parentNode is Document;
    case 'scope':
      return scope == null ? el.parentNode is Document : el == scope;
    case 'checked':
      if (tag == 'input') {
        final type = (attributeOf(el, 'type') ?? '').toLowerCase();
        return (type == 'checkbox' || type == 'radio') && attributeOf(el, 'checked') != null;
      }
      return tag == 'option' && optionSelected(el);
    case 'disabled':
      return _formControls.contains(tag) && isDisabled(el);
    case 'enabled':
      return _formControls.contains(tag) && !isDisabled(el);
    case 'link' || 'any-link':
      return (tag == 'a' || tag == 'area') && attributeOf(el, 'href') != null;
    case 'required' || 'optional':
      if (tag != 'input' && tag != 'select' && tag != 'textarea') return false;
      return (attributeOf(el, 'required') != null) == (name == 'required');
    default:
      return false; // _neverPseudos
  }
}

int _typeIndex(Element el, {required bool fromEnd}) {
  var n = 1;
  final tag = el.localName;
  for (var s = fromEnd ? el.nextElementSibling : el.previousElementSibling;
      s != null;
      s = fromEnd ? s.nextElementSibling : s.previousElementSibling) {
    if (s.localName == tag) n++;
  }
  return n;
}

bool _matchNth(Element el, _Nth p, Element? scope) {
  final fromEnd = p.name.startsWith('nth-last');
  final ofType = p.name.endsWith('of-type');
  if (p.of != null && !p.of!.matches(el, scope: scope)) return false;
  var index = 1;
  for (var s = fromEnd ? el.nextElementSibling : el.previousElementSibling;
      s != null;
      s = fromEnd ? s.nextElementSibling : s.previousElementSibling) {
    if (ofType ? s.localName == el.localName : (p.of == null || p.of!.matches(s, scope: scope))) index++;
  }
  if (p.a == 0) return index == p.b;
  final k = index - p.b;
  return k % p.a == 0 && k ~/ p.a >= 0;
}

bool _matchHas(Element el, SelectorList list, Element? scope) {
  for (final c in list._items) {
    final shallow = c.compounds.length == 1;
    final candidates = <Element>[];
    switch (c.leading) {
      case '>' when shallow:
        candidates.addAll(el.children);
      case '+' when shallow:
        final s = el.nextElementSibling;
        if (s != null) candidates.add(s);
      case '~' when shallow:
        for (var s = el.nextElementSibling; s != null; s = s.nextElementSibling) {
          candidates.add(s);
        }
      case '+' || '~':
        for (var s = el.nextElementSibling; s != null; s = s.nextElementSibling) {
          candidates.add(s);
          _descendants(s, candidates);
        }
      default:
        _descendants(el, candidates);
    }
    for (final x in candidates) {
      if (_matchComplex(x, c, c.compounds.length - 1, scope, el)) return true;
    }
  }
  return false;
}

void _descendants(Element root, List<Element> out) {
  final stack = <Element>[...root.children.reversed];
  while (stack.isNotEmpty) {
    final e = stack.removeLast();
    out.add(e);
    stack.addAll(e.children.reversed);
  }
}

// ---------------------------------------------------------------------------
// 表单相关的几个判断，DOM 那边取值时也用。

/// 选项是否选中：照浏览器的默认选中规则（单选框没有 selected 时选第一个能选的）。
bool optionSelected(Element option) {
  Element? select;
  for (var p = option.parent; p != null; p = p.parent) {
    if (p.localName == 'select') {
      select = p;
      break;
    }
    if (p.localName != 'optgroup') break;
  }
  if (select == null) return attributeOf(option, 'selected') != null;
  return selectedOptions(select).contains(option);
}

/// select 里选中的选项。
List<Element> selectedOptions(Element select) {
  final options = optionsOf(select);
  final multiple = attributeOf(select, 'multiple') != null;
  final marked = [for (final o in options) if (attributeOf(o, 'selected') != null) o];
  if (multiple) return marked;
  if (marked.isNotEmpty) return [marked.last];
  final size = int.tryParse(attributeOf(select, 'size') ?? '') ?? 1;
  if (size > 1) return const [];
  for (final o in options) {
    if (!isDisabled(o)) return [o];
  }
  return const [];
}

/// select 下的选项，含 optgroup 里的。
List<Element> optionsOf(Element select) => [
  for (final c in select.children)
    if (c.localName == 'option')
      c
    else if (c.localName == 'optgroup')
      for (final o in c.children)
        if (o.localName == 'option') o,
];

/// 表单控件是否禁用：自己有 disabled，或在禁用的 fieldset 里（不在它第一个 legend 里），
/// 选项还看所在的 optgroup。
bool isDisabled(Element el) {
  if (attributeOf(el, 'disabled') != null) return true;
  if (el.localName == 'option') {
    final p = el.parent;
    return p != null && p.localName == 'optgroup' && attributeOf(p, 'disabled') != null;
  }
  Element child = el;
  for (var p = el.parent; p != null; child = p, p = p.parent) {
    if (p.localName == 'fieldset' && attributeOf(p, 'disabled') != null) {
      final legend = p.children.where((c) => c.localName == 'legend').firstOrNull;
      if (legend == null || child != legend) return true;
    }
  }
  return false;
}
