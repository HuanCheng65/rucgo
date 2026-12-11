/// 把 JS 交来的界面树画成 RUCGo 自己的组件。
///
/// 每次状态变化 JS 都交来一整棵新树，这里照着重新建 widget；哪些真要改、哪些不动由
/// Flutter 自己比对（带 key 的按 key 认），所以不需要在 JS 那边做 diff。
library;

import 'package:flutter/material.dart';

import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';

class MiniNode {
  MiniNode(this.type, this.props, this.children);

  final String type;
  final Map<String, Object?> props;
  final List<MiniNode> children;

  /// 解析一棵树，顺便数节点。
  static MiniNode parse(Object? json, List<int> count) {
    final m = json! as Map<String, Object?>;
    count[0]++;
    final c = m['c'] as List<Object?>?;
    return MiniNode(
      m['t']! as String,
      (m['p'] as Map<String, Object?>?) ?? const {},
      c == null ? const [] : [for (final x in c) parse(x, count)],
    );
  }

  String? str(String k) => props[k] as String?;
  bool flag(String k) => props[k] == true;

  /// 事件处理函数的编号，没有就是 null。
  int? handler(String k) => switch (props[k]) {
        {r'$h': final int id} => id,
        _ => null,
      };

  Key? get key => switch (props['key']) {
        final String k => ValueKey(k),
        _ => null,
      };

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

typedef MiniEvent = void Function(int handler, Object? value);

class MiniRenderer {
  MiniRenderer(this.onEvent, {required this.onRange, this.controller, this.bottomInset = 0});

  final MiniEvent onEvent;

  /// 列表要行。与用户操作分开：自动测量时用户操作不收，要行照收。
  final MiniEvent onRange;
  final ScrollController? controller;
  final double bottomInset;

  VoidCallback? _tap(MiniNode n, [String k = 'onTap']) {
    final id = n.handler(k);
    return id == null ? null : () => onEvent(id, null);
  }

  Widget page(MiniNode n) {
    assert(n.type == 'Page');
    return RucPage(
      title: n.str('title') ?? '',
      controller: controller,
      slivers: [
        for (final c in n.children)
          if (c.type == 'VList')
            _virtual(c)
          else if (c.type == 'List')
            SliverList.builder(
              itemCount: c.children.length,
              itemBuilder: (context, i) => build(c.children[i]),
            )
          else
            SliverToBoxAdapter(child: build(c)),
        SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
      ],
    );
  }

  /// 同一个节点对象建过的 widget。只在第二轮有用：第一轮每次都是新对象。
  final _cache = Expando<Widget>();

  Widget build(MiniNode n) => _cache[n] ??= _build(n);

  /// 第二轮的长列表：JS 只给了 from 起的一段行。建到这段边上（或段外）时请 JS 挪窗口；
  /// 段外的行先用同高的空白占位，JS 交回来就换上。
  Widget _virtual(MiniNode n) {
    final count = n.props['count']! as int;
    final from = n.props['from']! as int;
    final rows = n.children;
    final handler = n.handler('onRange');
    void ask(int i) {
      if (handler == null || _asked == (handler, from)) return;
      _asked = (handler, from);
      final e = epoch;
      // 换了应用就不发：编号在新的引擎里指的是别的函数。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (e == epoch) onRange(handler, i);
      });
    }

    return SliverList.builder(
      itemCount: count,
      itemBuilder: (context, i) {
        final k = i - from;
        if (k < 0 || k >= rows.length) {
          ask(i);
          blanks++;
          return const SizedBox(height: 64);
        }
        if ((k >= rows.length - 15 && from + rows.length < count) || (k < 15 && from > 0)) ask(i);
        return build(rows[k]);
      },
    );
  }

  (int, int)? _asked;

  /// 建过多少个空白占位行（JS 还没交来的行）。
  int blanks = 0;

  /// 换应用、重起引擎时加一。
  int epoch = 0;

  Widget _build(MiniNode n) {
    final key = n.key;
    switch (n.type) {
      case 'Card':
        return Padding(
          key: key,
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
          child: RucCard(
            title: n.str('title') ?? '',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final c in n.children) build(c)],
            ),
          ),
        );
      case 'Stack':
        final gap = _gap(n.str('gap'));
        final pad = _gap(n.str('pad'));
        final children = [for (final c in n.children) build(c)];
        return Padding(
          key: key,
          padding: EdgeInsets.all(pad),
          child: n.str('dir') == 'h'
              ? Wrap(spacing: gap, runSpacing: gap, children: children)
              : Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: gap, children: children),
        );
      case 'Text':
        return Builder(key: key, builder: (context) {
          var style = _role(context.type, n.str('role'));
          if (n.flag('numeric')) {
            style = style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
          }
          return Text(n.str('text') ?? '', style: style);
        });
      case 'Chip':
        return RucChip(
          key: key,
          label: n.str('label') ?? '',
          selected: n.flag('selected'),
          onPressed: _tap(n) ?? () {},
        );
      case 'Button':
        return RucButton(key: key, label: n.str('label') ?? '', primary: n.flag('primary'), onPressed: _tap(n));
      case 'Expand':
        return RucExpand(
          key: key,
          open: n.flag('open'),
          builder: (_) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final c in n.children) build(c)],
          ),
        );
      case 'Row':
        return RucListRow(
          key: key,
          title: n.str('title') ?? '',
          meta: n.str('meta'),
          badge: n.str('badge'),
          onTap: _tap(n),
        );
      case 'List':
        return Column(key: key, children: [for (final c in n.children) build(c)]);
      case 'Search':
        return _SearchNode(
          key: key,
          hint: n.str('hint') ?? '',
          value: n.str('value') ?? '',
          onChanged: switch (n.handler('onChange')) {
            final int id => (v) => onEvent(id, v),
            null => null,
          },
        );
      default:
        return Text('不认识的组件 ${n.type}', key: key);
    }
  }

  static double _gap(String? name) => switch (name) {
        'xs' => Gap.xs,
        's' => Gap.s,
        'm' => Gap.m,
        'l' => Gap.l,
        'xl' => Gap.xl,
        'xxl' => Gap.xxl,
        _ => 0,
      };

  /// Material 3 的文字角色对到 RucTypography。
  static TextStyle _role(RucTypography t, String? role) => switch (role) {
        'displayLarge' || 'displayMedium' => t.figureXL,
        'displaySmall' => t.figureL,
        'headlineLarge' => t.pageTitle,
        'headlineMedium' => t.figureM,
        'headlineSmall' || 'titleLarge' => t.heading,
        'titleMedium' => t.rowTitle,
        'titleSmall' => t.label,
        'bodySmall' || 'labelMedium' => t.rowMeta,
        'labelLarge' => t.button,
        'labelSmall' => t.badge,
        _ => t.body,
      };
}

/// 输入框自己留着光标与输入法状态；每敲一个字把整段文字交给 JS。JS 交回来的值
/// 与框里不同时（比如 JS 清空了）才改框里的字。
class _SearchNode extends StatefulWidget {
  const _SearchNode({super.key, required this.hint, required this.value, required this.onChanged});

  final String hint;
  final String value;
  final ValueChanged<String>? onChanged;

  @override
  State<_SearchNode> createState() => _SearchNodeState();
}

class _SearchNodeState extends State<_SearchNode> {
  late final _controller = TextEditingController(text: widget.value);
  var _last = '';

  /// 交给 JS 的值。JS 后台跑时，交回来的可能是几个字之前的旧值，不能拿它盖掉框里的字。
  final _sent = <String>{};

  @override
  void initState() {
    super.initState();
    _last = widget.value;
    _controller.addListener(() {
      final text = _controller.text;
      if (text == _last) return;
      _last = text;
      if (_sent.length > 64) _sent.clear();
      _sent.add(text);
      widget.onChanged?.call(text);
    });
  }

  @override
  void didUpdateWidget(_SearchNode old) {
    super.didUpdateWidget(old);
    if (widget.value != _controller.text && !_sent.contains(widget.value)) {
      _last = widget.value;
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RucSearchField(controller: _controller, hint: widget.hint, onSubmitted: (_) {}, onPage: true);
}

/// 第二轮：宿主这边留着全部节点（按编号），每次只收补丁。没变的节点保持同一个
/// [MiniNode] 对象，渲染器就能原样复用它上次建的 widget，Flutter 不再往下比。
class MiniTree {
  final _raw = <int, (String, Map<String, Object?>, List<int>)>{};
  final _parent = <int, int>{};
  final _built = <int, MiniNode>{};
  int _root = 0;

  int get size => _raw.length;

  /// 收一份补丁，返回补丁里的节点数。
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
    _root = patch['root']! as int;
    return nodes.length;
  }

  MiniNode get root => _resolve(_root);

  MiniNode _resolve(int id) => _built[id] ??= () {
        final (t, p, c) = _raw[id]!;
        return MiniNode(t, p, [for (final x in c) _resolve(x)]);
      }();
}
