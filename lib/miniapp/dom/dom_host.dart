/// 迷你应用里 DOMParser 背后的那一端：在 Dart 这边用 package:html 解析网页，应用拿到的是只读节点。
///
/// runtime.js 通过同步通道 `rucgo.dom` 调 [DomHost.handle]，每个节点用一个数字编号来回传。
/// 一次查询把找到的元素连同标签名、属性一起带回去，文档只读，带回去的不会过期。
/// 文档在应用那边没人引用后由 runtime.js 通知释放；同时留着的网页有总量上限。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'selector.dart';

/// 节点交回给应用的样子：`[编号, 类型, …]`。元素 `[id, 1, tagName, localName, [名, 值, …], 文字或 null]`
/// （只有文字的元素带上 textContent）；
/// 文字、注释 `[id, 3|8, 内容]`；文档类型 `[id, 10, 名字]`；文档 `[id, 9]`。
typedef NodeRecord = List<Object?>;

class DomHost {
  DomHost({this.maxChars = 32 << 20});

  /// 同时留着的网页源码总字数上限。
  final int maxChars;

  final _nodes = <int, Node>{};
  final _ids = Expando<int>();
  final _docOf = <int, int>{};
  final _docs = <int, _Doc>{};
  int _next = 1;
  int _chars = 0;

  /// 处理一次调用。出错时交回 `{'e': 类型, 'm': 消息}`，runtime.js 照类型抛出异常。
  Object? handle(Object? message) {
    final args = message! as List;
    final op = args[0] as String;
    try {
      return _dispatch(op, args);
    } on SelectorSyntaxError catch (e) {
      return {'e': 'SyntaxError', 'm': e.toString()};
    } on _DomError catch (e) {
      return {'e': e.type, 'm': e.message};
    }
  }

  int get liveDocuments => _docs.length;

  Object? _dispatch(String op, List args) {
    switch (op) {
      case 'parse':
        return _parse(args[1] as String);
      case 'free':
        _free(args[1] as int);
        return null;
    }
    final node = _node(args[1]);
    switch (op) {
      case 'q':
        final list = SelectorList.parse(args[2] as String);
        final first = args[3] != true;
        final found = list.query(node, first: first, scope: node is Element ? node : null);
        return first ? (found.isEmpty ? null : _record(found.first)) : [for (final e in found) _record(e)];
      case 'm':
        return SelectorList.parse(args[2] as String).matches(_element(node), scope: _element(node));
      case 'closest':
        final el = _element(node);
        final list = SelectorList.parse(args[2] as String);
        for (Element? p = el; p != null; p = p.parent) {
          if (list.matches(p, scope: el)) return _record(p);
        }
        return null;
      case 'kids':
        return [for (final n in node.nodes) _record(n)];
      case 'up':
        final p = node.parentNode;
        return p == null ? null : _record(p);
      case 'text':
        return node is Document ? null : node.text;
      case 'itext':
        return innerText(_element(node));
      case 'html':
        final el = _element(node);
        return args[2] == true ? el.outerHtml : el.innerHtml;
      case 'value':
        return controlValue(_element(node));
      case 'form':
        return [
          for (final (name, value) in formEntries(_element(node))) [name, value],
        ];
      case 'byId':
        final want = args[2] as String;
        for (final el in _walk(node)) {
          if (attributeOf(el, 'id') == want) return _record(el);
        }
        return null;
      default:
        throw _DomError('TypeError', '不认识的 DOM 操作 $op');
    }
  }

  NodeRecord _parse(String source) {
    if (_chars + source.length > maxChars) {
      throw _DomError(
        'RangeError',
        '同时留着的网页太多（上限 ${maxChars >> 20}M 字），用完的文档不要再引用，或者先取出要的数据再解析下一个',
      );
    }
    final doc = html.parse(source);
    final id = _idOf(doc, null);
    _docs[id] = _Doc(source.length);
    _docs[id]!.ids.add(id);
    _chars += source.length;
    return [id, 9];
  }

  void _free(int docId) {
    final d = _docs.remove(docId);
    if (d == null) return;
    _chars -= d.chars;
    for (final id in d.ids) {
      _nodes.remove(id);
      _docOf.remove(id);
    }
  }

  Node _node(Object? id) {
    final n = _nodes[id];
    if (n == null) throw _DomError('TypeError', '这个节点所在的文档已经释放了');
    return n;
  }

  Element _element(Node n) {
    if (n is Element) return n;
    throw _DomError('TypeError', '这个操作只能用在元素上');
  }

  int _idOf(Node n, int? doc) {
    final known = _ids[n];
    if (known != null) return known;
    final id = _next++;
    _ids[n] = id;
    _nodes[id] = n;
    if (doc != null) {
      _docOf[id] = doc;
      _docs[doc]!.ids.add(id);
    } else {
      _docOf[id] = id;
    }
    return id;
  }

  int _docIdFor(Node n) {
    Node top = n;
    while (top.parentNode != null) {
      top = top.parentNode!;
    }
    final id = _ids[top];
    if (id == null) throw _DomError('TypeError', '节点不在任何文档里');
    return _docOf[id]!;
  }

  NodeRecord _record(Node n) {
    final id = _ids[n] ?? _idOf(n, _docIdFor(n));
    return switch (n) {
      Element() => [
        id,
        1,
        n.namespaceUri == 'http://www.w3.org/1999/xhtml' ? n.localName!.toUpperCase() : n.localName,
        n.localName,
        [
          for (final e in n.attributes.entries) ...[e.key.toString(), e.value],
        ],
        _leafText(n),
      ],
      Text() => [id, 3, n.data],
      Comment() => [id, 8, n.data ?? ''],
      DocumentType() => [id, 10, n.name ?? 'html'],
      Document() => [id, 9],
      _ => [id, 11],
    };
  }
}

/// 只有文字、没有子元素的元素（表格的格子、链接、选项……）把 textContent 一起带回去，省一次来回。
String? _leafText(Element el) {
  final nodes = el.nodes;
  if (nodes.length == 1) {
    final only = nodes.first;
    return only is Text && only.data.length <= 1024 ? only.data : null;
  }
  if (nodes.isEmpty) return '';
  final out = StringBuffer();
  for (final n in nodes) {
    if (n is Text) {
      out.write(n.data);
    } else if (n is! Comment) {
      return null;
    }
    if (out.length > 1024) return null;
  }
  return out.toString();
}

class _Doc {
  _Doc(this.chars);
  final int chars;
  final ids = <int>[];
}

class _DomError implements Exception {
  _DomError(this.type, this.message);
  final String type;
  final String message;
}

Iterable<Element> _walk(Node root) sync* {
  final stack = <Node>[...root.nodes.reversed];
  while (stack.isNotEmpty) {
    final n = stack.removeLast();
    if (n is! Element) continue;
    yield n;
    for (var i = n.nodes.length - 1; i >= 0; i--) {
      stack.add(n.nodes[i]);
    }
  }
}

// ---------------------------------------------------------------------------
// 取值

/// 控件的 value，照浏览器：没写 value 的勾选框是 'on'，textarea 是里面的文字，
/// select 是选中的第一个选项的值，option 没写 value 时是它的文字。
String controlValue(Element el) {
  switch (el.localName) {
    case 'input':
      final v = attributeOf(el, 'value');
      if (v != null) return _stripNewlines(v);
      final type = (attributeOf(el, 'type') ?? '').toLowerCase();
      return type == 'checkbox' || type == 'radio' ? 'on' : '';
    case 'textarea':
      final t = el.text;
      return t.startsWith('\n') ? t.substring(1) : t;
    case 'select':
      final s = selectedOptions(el);
      return s.isEmpty ? '' : controlValue(s.first);
    case 'option':
      return attributeOf(el, 'value') ?? _collapse(el.text);
    default:
      return attributeOf(el, 'value') ?? '';
  }
}

String _stripNewlines(String v) => v.replaceAll(RegExp('[\r\n]'), '');

String _collapse(String s) => s.replaceAll(RegExp(r'[ \t\n\f\r]+'), ' ').trim();

const _listed = {'input', 'select', 'textarea', 'button', 'object', 'output', 'fieldset'};

/// 表单提交时会带上的字段，照 HTML 标准「构造表单数据集」：按文档顺序，跳过没名字的、禁用的、
/// 按钮类、没勾的勾选框和单选框、文件框；表单外用 form="id" 挂进来的也算。
List<(String, String)> formEntries(Element form) {
  if (form.localName != 'form') throw _DomError('TypeError', 'FormData 只能从 <form> 元素构造');
  Node top = form;
  while (top.parentNode != null) {
    top = top.parentNode!;
  }
  final formId = attributeOf(form, 'id');
  final out = <(String, String)>[];
  for (final el in _walk(top)) {
    if (!_listed.contains(el.localName)) continue;
    final owner = attributeOf(el, 'form');
    final belongs = owner != null ? (formId != null && owner == formId) : _insideForm(el) == form;
    if (!belongs) continue;
    final name = attributeOf(el, 'name');
    if (name == null || name.isEmpty || isDisabled(el)) continue;
    switch (el.localName) {
      case 'input':
        final type = (attributeOf(el, 'type') ?? 'text').toLowerCase();
        switch (type) {
          case 'submit' || 'button' || 'reset' || 'image' || 'file':
            continue;
          case 'checkbox' || 'radio':
            if (attributeOf(el, 'checked') == null) continue;
            out.add((name, controlValue(el)));
          case 'hidden' when name.toLowerCase() == '_charset_':
            out.add((name, 'UTF-8'));
          default:
            out.add((name, controlValue(el)));
        }
      case 'select':
        for (final o in selectedOptions(el)) {
          if (!isDisabled(o)) out.add((name, controlValue(o)));
        }
      case 'textarea':
        out.add((name, controlValue(el).replaceAll(RegExp(r'\r\n|\r|\n'), '\r\n')));
      default:
        break; // 按钮、object、output、fieldset 不带值
    }
  }
  return out;
}

Element? _insideForm(Element el) {
  for (var p = el.parent; p != null; p = p.parent) {
    if (p.localName == 'form') return p;
  }
  return null;
}

// ---------------------------------------------------------------------------
// innerText

const _skipTags = {'script', 'style', 'noscript', 'template', 'head', 'title', 'iframe', 'object', 'svg', 'select'};

const _blockTags = {
  'address', 'article', 'aside', 'blockquote', 'center', 'dd', 'details', 'dialog', 'div', 'dl', 'dt', //
  'fieldset', 'figcaption', 'figure', 'footer', 'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'hgroup',
  'hr', 'li', 'main', 'menu', 'nav', 'ol', 'pre', 'section', 'summary', 'table', 'tbody', 'thead', 'tfoot',
  'ul', 'caption', 'legend', 'option', 'body', 'html',
};

/// 照浏览器 innerText 的大意：没有样式可看，按标签猜块级、表格；`<br>` 换行，
/// `<p>` 前后空一行，同一行的格子用制表符隔开，空白折成一个空格，不显示的标签跳过。
String innerText(Element root) => (_InnerText()..walk(root, root.localName == 'pre', top: true)).out.toString();

class _InnerText {
  final out = StringBuffer();
  var _breaks = 0;
  var _space = false;
  var _lineStart = true;

  void walk(Node n, bool pre, {bool top = false}) {
    if (n is Text) {
      _text(n.data, pre);
      return;
    }
    if (n is! Element) return;
    final tag = n.localName ?? '';
    if (!top) {
      if (_skipTags.contains(tag) || attributeOf(n, 'hidden') != null) return;
      if (tag == 'br') {
        _flush();
        _raw('\n');
        return;
      }
    }
    final isPre = pre || tag == 'pre' || tag == 'textarea';
    final breaks = top ? 0 : tag == 'p' ? 2 : (_blockTags.contains(tag) || tag == 'tr') ? 1 : 0;
    _need(breaks);
    for (final c in n.nodes) {
      walk(c, isPre);
    }
    if (!top && (tag == 'td' || tag == 'th') && n.nextElementSibling != null) {
      _flush();
      _raw('\t');
    }
    _need(breaks);
  }

  void _need(int breaks) {
    if (breaks > _breaks) _breaks = breaks;
  }

  void _flush() {
    if (_breaks > 0 && out.isNotEmpty) _raw('\n' * _breaks);
    _breaks = 0;
  }

  void _raw(String s) {
    out.write(s);
    _space = false;
    _lineStart = true;
  }

  void _text(String data, bool pre) {
    if (pre) {
      if (data.isEmpty) return;
      _flush();
      if (_space && !_lineStart) out.write(' ');
      out.write(data);
      _space = false;
      _lineStart = data.endsWith('\n');
      return;
    }
    final collapsed = data.replaceAll(_asciiWsRun, ' ');
    if (collapsed.startsWith(' ')) _space = true;
    final core = collapsed.trim();
    if (core.isEmpty) return;
    _flush();
    if (_space && !_lineStart) out.write(' ');
    out.write(core);
    _space = collapsed.endsWith(' ');
    _lineStart = false;
  }
}

final _asciiWsRun = RegExp(r'[ \t\n\f\r]+');
