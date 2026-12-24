/// 写应用时给模型看的界面：把试画出的界面树写成缩进的文字大纲，顺带挑出看得出的问题。
///
/// 模型看不到屏幕，这份大纲就是它的「截图」：有哪些组件、写了什么字、哪里能点。
library;

import 'dart:convert';

import '../pages.dart' show overlayNodes, stackedPages;
import '../tree.dart';

/// 渲染器认得的组件（render.dart、pages.dart、tile_view.dart）。别的名字会画成「不认识的组件」。
const miniComponents = {
  'Pages', 'Page', 'Section', 'Row', 'Field', 'Stat', 'Button', 'Toggle', 'Link', 'Slider', 'Chips', 'Progress', //
  'Checklist', 'Chart', 'Badge', 'Message', 'Menu', 'AskRemi', 'Empty', 'Loading', //
  'Stack', 'Grid', 'Box', 'Text', 'Icon', 'Image', 'Spacer', 'Scroll', 'Gesture', 'VList', 'Group', //
  'Tile', 'Line', 'List', 'Ring', 'Canvas', //
  'Rect', 'Circle', 'Segment', 'Path', 'Label', 'Picture', //
  'Sheet', 'Dialog', 'Toast', 'Tabs', 'Search', 'Choice', 'Segmented', 'IconButton', 'LoadMore',
};

/// 可以直接装着一个 Page 的：页面栈、上一页（压下一页）、标签栏（当前那一格）、面板。
const _pageParents = {'Pages', 'Page', 'Tabs', 'Sheet'};

/// 大纲里每个节点写哪几个属性（按顺序找第一个有的当标题，其余写成 key=value）。
const _titleKeys = ['title', 'label', 'text', 'message', 'value', 'prompt', 'name'];
const _skip = {'key', 'children'};
const _maxLines = 300;

/// 缩进两格一层。处理函数写成 [onPress] 这样。[ids] 为真时能操作的节点后面写上编号
/// `#12`（rucgo tap 12 用），否则不写编号。
String miniOutline(MiniNode root, {bool ids = false}) =>
    _outline(root.type == 'Pages' ? root.children : [root], ids: ids);

/// 正在看的那一页：压在最上面的，没有压着的就是首页。[path] 是从首页到它各页的标题。
({MiniNode page, List<String> path}) currentPage(MiniNode root) {
  final home = root.type == 'Pages' ? (root.children.firstOrNull ?? root) : root;
  final stacked = stackedPages(root);
  return (
    page: stacked.lastOrNull ?? home,
    path: [for (final p in [home, ...stacked]) _title(p)],
  );
}

/// 一页的标题。标签栏取当前那一格的页，面板取里面那个页。
String _title(MiniNode n) {
  if (n.str('title') case final t?) return t;
  final inner = n.children.where((c) => c.type == 'Page').firstOrNull;
  if (n.type != 'Page' && inner != null) return _title(inner);
  return n.type;
}

/// 调试用的大纲：只列正在看的那一页（压在下面的页不列），能操作的节点带编号。
String miniPageOutline(MiniNode root) {
  final (:page, :path) = currentPage(root);
  final overlays = overlayNodes(root);
  return [
    '页面：${path.map((t) => '「$t」').join(' › ')}',
    _outline([page], ids: true, nested: false),
    if (overlays.isNotEmpty) '浮在页面上：\n${_outline(overlays, ids: true)}',
  ].join('\n');
}

/// [nested] 为假时不往下列 Page 里套着的 Page（那是压在上面的下一页）。
String _outline(List<MiniNode> tops, {required bool ids, bool nested = true}) {
  final lines = <String>[];
  var cut = 0;
  void walk(MiniNode n, int depth) {
    if (lines.length >= _maxLines) {
      cut++;
      return;
    }
    // 只包着几段字的（按钮、Box 里的一行字）：字并进这一行，不再往下列。
    final inline = n.children.isNotEmpty && n.children.every((c) => c.type == 'Text' && c.children.isEmpty) &&
        _titleKeys.every((k) => n.str(k) == null);
    lines.add(
        '${'  ' * depth}${describeNode(n, ids: ids, text: inline ? n.children.map((c) => c.str('text') ?? '').join() : null)}');
    if (inline) return;
    if (n.type == 'Canvas') {
      // 图形可能上百个：只列有字的和能点的，其余按种类计数。
      final rest = <String, int>{};
      var listed = 0;
      for (final c in n.children) {
        if ((c.type == 'Label' || c.handler('onPress') != null) && listed < 60) {
          listed++;
          walk(c, depth + 1);
        } else {
          rest[c.type] = (rest[c.type] ?? 0) + 1;
        }
      }
      if (rest.isNotEmpty) {
        lines.add('${'  ' * (depth + 1)}（另有 ${rest.entries.map((e) => '${e.key}×${e.value}').join('、')}）');
      }
      return;
    }
    for (final c in n.children) {
      if (!nested && c.type == 'Page' && n.type == 'Page') continue;
      walk(c, depth + 1);
    }
  }

  // 最外层的页面栈只是个壳。
  for (final top in tops) {
    walk(top, 0);
  }
  if (cut > 0) lines.add('…（还有 $cut 个节点没列出）');
  return lines.join('\n');
}

/// 一个节点的一行描述，如 `Row「菜鸟驿站」 meta="3-2-1105" [onPress]`；[ids] 为真且能操作时
/// 末尾加编号，如 `… [onPress] #12`。
String describeNode(MiniNode n, {String? text, bool ids = false}) {
  final b = StringBuffer(n.type);
  final title = text ?? _titleKeys.map(n.str).nonNulls.firstOrNull;
  if (title != null) b.write('「${_short(title)}」');
  final events = <String>[];
  var embedded = false;
  var usedTitle = false;
  for (final MapEntry(:key, :value) in n.props.entries) {
    if (_skip.contains(key) || value == null || value == false) continue;
    if (!usedTitle && title != null && _titleKeys.contains(key) && n.str(key) == title) {
      usedTitle = true;
      continue;
    }
    if (value case {r'$h': int _}) {
      events.add(key);
      continue;
    }
    final raw = jsonEncode(value);
    if (_fn.hasMatch(raw)) embedded = true;
    b.write(' $key=${_short(raw.replaceAll(_fn, 'fn'))}');
  }
  if (events.isNotEmpty) b.write(' [${events.join(', ')}]');
  if (ids && (events.isNotEmpty || embedded)) b.write(' #${n.id}');
  return b.toString();
}

/// 树里看得出的问题：不认识的组件、Page 不在最外层等。
List<String> miniTreeProblems(MiniNode root) {
  final out = <String>{};
  void walk(MiniNode n, MiniNode? parent) {
    if (!miniComponents.contains(n.type)) {
      out.add('不认识的组件 ${n.type}，可用的组件见 /sdk/ui.ts');
    }
    if (n.type == 'Page' && parent != null && !_pageParents.contains(parent.type)) {
      out.add('Page 只能在最外层（或直接套在 Page、Tabs 里），现在套在 ${parent.type} 里');
    }
    for (final c in n.children) {
      walk(c, n);
    }
  }

  walk(root, null);
  return [...out];
}

/// 嵌着的处理函数（如 Page 的 actions）写成 fn。
final _fn = RegExp(r'\{"\$h":\d+\}');

String _short(String s) {
  final one = s.replaceAll('\n', '⏎');
  return one.length <= 60 ? one : '${one.substring(0, 59)}…';
}
