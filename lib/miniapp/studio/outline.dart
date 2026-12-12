/// 写应用时给模型看的界面：把试画出的界面树写成缩进的文字大纲，顺带挑出看得出的问题。
///
/// 模型看不到屏幕，这份大纲就是它的「截图」：有哪些组件、写了什么字、哪里能点。
library;

import 'dart:convert';

import '../tree.dart';

/// 渲染器认得的组件（render.dart、pages.dart、tile_view.dart）。别的名字会画成「不认识的组件」。
const miniComponents = {
  'Pages', 'Page', 'Section', 'Row', 'Field', 'Stat', 'Button', 'Toggle', 'Slider', 'Chips', 'Progress', //
  'Checklist', 'Chart', 'Badge', 'Message', 'Menu', 'AskRemi', 'Empty', 'Loading', //
  'Stack', 'Grid', 'Box', 'Text', 'Icon', 'Image', 'Spacer', 'Scroll', 'Gesture', 'VList', 'Group', //
  'Tile', 'Line', 'List', 'Ring', 'Canvas', //
  'Rect', 'Circle', 'Segment', 'Path', 'Label', 'Picture',
};

/// 大纲里每个节点写哪几个属性（按顺序找第一个有的当标题，其余写成 key=value）。
const _titleKeys = ['title', 'label', 'text', 'value', 'prompt', 'name'];
const _skip = {'key', 'children'};
const _maxLines = 300;

/// 缩进两格一层。处理函数写成 [onPress] 这样，不写编号。
String miniOutline(MiniNode root) {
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
    lines.add('${'  ' * depth}${describeNode(n, text: inline ? n.children.map((c) => c.str('text') ?? '').join() : null)}');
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
      walk(c, depth + 1);
    }
  }

  // 最外层的页面栈只是个壳。
  for (final top in root.type == 'Pages' ? root.children : [root]) {
    walk(top, 0);
  }
  if (cut > 0) lines.add('…（还有 $cut 个节点没列出）');
  return lines.join('\n');
}

/// 一个节点的一行描述，如 `Row「菜鸟驿站」 meta="3-2-1105" [onPress]`。
String describeNode(MiniNode n, {String? text}) {
  final b = StringBuffer(n.type);
  final title = text ?? _titleKeys.map(n.str).nonNulls.firstOrNull;
  if (title != null) b.write('「${_short(title)}」');
  final events = <String>[];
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
    b.write(' $key=${_short(_json(value))}');
  }
  if (events.isNotEmpty) b.write(' [${events.join(', ')}]');
  return b.toString();
}

/// 树里看得出的问题：不认识的组件、Page 不在最外层等。
List<String> miniTreeProblems(MiniNode root) {
  final out = <String>{};
  void walk(MiniNode n, MiniNode? parent) {
    if (!miniComponents.contains(n.type)) {
      out.add('不认识的组件 ${n.type}，可用的组件见 /sdk/ui.ts');
    }
    if (n.type == 'Page' && parent != null && parent.type != 'Page' && parent.type != 'Pages') {
      out.add('Page 只能在最外层（或直接套在 Page 里当下一页），现在套在 ${parent.type} 里');
    }
    for (final c in n.children) {
      walk(c, n);
    }
  }

  walk(root, null);
  return [...out];
}

/// 嵌着的处理函数（如 Page 的 actions）写成 fn。
String _json(Object? v) => jsonEncode(v).replaceAll(RegExp(r'\{"\$h":\d+\}'), 'fn');

String _short(String s) {
  final one = s.replaceAll('\n', '⏎');
  return one.length <= 60 ? one : '${one.substring(0, 59)}…';
}
