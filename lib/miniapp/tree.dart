/// 迷你应用的界面树在宿主这边的样子。
///
/// JS 每一步只交回重算过的节点（补丁）。这里按编号存着全部节点；没变的节点保持同一个
/// [MiniNode] 对象，渲染器据此原样复用上次建的 widget，Flutter 不再往下比。
library;

import 'package:flutter/foundation.dart';

@immutable
class MiniNode {
  const MiniNode(this.id, this.type, this.props, this.children);

  final int id;
  final String type;
  final Map<String, Object?> props;
  final List<MiniNode> children;

  String? str(String k) => switch (props[k]) {
        final String s => s,
        final num n => '$n',
        _ => null,
      };

  bool flag(String k) => props[k] == true;

  num? number(String k) => props[k] as num?;

  /// 事件处理函数的编号，没有就是 null。
  int? handler(String k) => switch (props[k]) {
        {r'$h': final int id} => id,
        _ => null,
      };

  /// 应用给的 key。
  Object? get key => props['key'];

  /// 深度优先找第一个满足条件的节点。
  MiniNode? find(bool Function(MiniNode) test) {
    if (test(this)) return this;
    for (final c in children) {
      final hit = c.find(test);
      if (hit != null) return hit;
    }
    return null;
  }
}

class MiniTree {
  final _raw = <int, (String, Map<String, Object?>, List<int>)>{};
  final _parent = <int, int>{};
  final _built = <int, MiniNode>{};

  /// 各处界面的根：`app` 是应用自己，`page.*` 是它接管的 App 页面。
  var _roots = const <String, int>{};

  /// 现存节点数。
  int get size => _raw.length;

  /// 收一份补丁 `{roots: {界面: 编号}, nodes: [{i, t, p, c}], drop: [编号]}`，返回补丁里的节点数。
  int apply(Map<String, Object?> patch) {
    for (final id in (patch['drop']! as List<Object?>).cast<int>()) {
      _raw.remove(id);
      _parent.remove(id);
      _built.remove(id);
    }
    final nodes = patch['nodes']! as List<Object?>;
    for (final n in nodes) {
      final m = n! as Map<String, Object?>;
      final id = m['i']! as int;
      final children = ((m['c'] as List<Object?>?) ?? const []).cast<int>();
      _raw[id] = (m['t']! as String, (m['p'] as Map<String, Object?>?) ?? const {}, children);
      for (final c in children) {
        _parent[c] = id;
      }
      // 自己和所有祖先都要换成新对象。
      for (int? x = id; x != null; x = _parent[x]) {
        _built.remove(x);
      }
    }
    _roots = (patch['roots']! as Map<String, Object?>).cast<String, int>();
    return nodes.length;
  }

  MiniNode? get root => rootOf('app');

  MiniNode? rootOf(String surface) => switch (_roots[surface]) {
        final int id when _raw.containsKey(id) => _resolve(id),
        _ => null,
      };

  MiniNode _resolve(int id) => _built[id] ??= () {
        final (t, p, c) = _raw[id]!;
        return MiniNode(id, t, p, [for (final x in c) ..._flat(_resolve(x))]);
      }();

  /// 交回多个节点的组件包着一层 Group（见 runtime.js）。这层不占位置：孩子直接算父节点的，
  /// 页边距、分组卡片、Stack 的间距都按摊平后的样子来。
  static Iterable<MiniNode> _flat(MiniNode n) => n.type == 'Group' ? n.children : [n];
}
