/// 插件改界面：只有一种写法，包住一个组件（[WrapPoint]）。插件拿到这个组件的数据和
/// 原来的样子（Original），交回新的样子；插槽就是包一个空的 Original。
///
/// - Dart 插件（App 自带）交 Flutter widget（[WidgetWrapper]）。
/// - JS 插件交一棵迷你应用的界面树，用迷你应用的渲染器画，`Original` 节点画成原来的组件。
///   在 build 里同步算（本线程 QuickJS + 按读过的字段记住结果），不会先闪一下原样。
///
/// 兜底：插件出错、超时、挪到后台了（后台的结果没法在 build 里同步拿到），这一层就画原样；
/// 连续出错 3 次由内核停用。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../miniapp/render.dart';
import '../miniapp/tree.dart';
import 'js_plugin.dart';
import 'kernel.dart';

/// 一个能被插件包住的界面组件。[toJson] 把数据编给 JS 插件看。
class WrapPoint<D> {
  const WrapPoint(this.name, {required this.toJson, this.describe = '', this.type});

  final String name;
  final Object? Function(D data) toJson;

  /// 给写应用看的一句话（生成进 SDK 的 WrapPoints，见 plugin_types.dart）。
  final String describe;

  /// [toJson] 交出的数据的形状（capabilities/general/schema.dart 的写法，另认 `{ref: 类型名}`、
  /// `{map: …}`）；null 表示不交数据。
  final Object? type;
}

typedef WidgetWrapper<D> = Widget Function(BuildContext context, D data, Widget original);

extension WrapWidget on PluginScope {
  void wrapWidget<D>(WrapPoint<D> point, WidgetWrapper<D> wrapper) => wrap(point.name, wrapper);
}

/// 放在 App 根上（MaterialApp.builder），让下面的 [PluginWrap] 找到内核；内核一变（装、撤
/// 插件）包过的组件重建。没有它时（单独测一个页面）[PluginWrap] 原样画。
class PluginHost extends StatefulWidget {
  const PluginHost({super.key, required this.kernel, required this.child});

  final Kernel kernel;
  final Widget child;

  @override
  State<PluginHost> createState() => _PluginHostState();
}

class _PluginHostState extends State<PluginHost> {
  late _KernelNotifier _notifier = _KernelNotifier(widget.kernel);

  @override
  void didUpdateWidget(PluginHost old) {
    super.didUpdateWidget(old);
    if (!identical(old.kernel, widget.kernel)) {
      _notifier.dispose();
      _notifier = _KernelNotifier(widget.kernel);
    }
  }

  @override
  void dispose() {
    _notifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PluginScope(notifier: _notifier, child: widget.child);
}

class _KernelNotifier extends ChangeNotifier {
  _KernelNotifier(this.kernel) {
    kernel.addChangeListener(_changed);
  }

  final Kernel kernel;
  var _disposed = false;

  // 内核可能在 build 里被改（插件出错停用），通知放到之后。
  void _changed() => scheduleMicrotask(() {
    if (!_disposed) notifyListeners();
  });

  @override
  void dispose() {
    _disposed = true;
    kernel.removeChangeListener(_changed);
    super.dispose();
  }
}

class _PluginScope extends InheritedNotifier<_KernelNotifier> {
  const _PluginScope({required super.notifier, required super.child});
}

/// 放在可包装组件外面：没有插件包它时原样返回 [child]。
class PluginWrap<D> extends StatelessWidget {
  const PluginWrap({super.key, required this.point, required this.data, required this.child});

  final WrapPoint<D> point;
  final D data;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final kernel = context.dependOnInheritedWidgetOfExactType<_PluginScope>()?.notifier?.kernel;
    if (kernel == null) return child;
    final wrappers = kernel.wrappers(point.name);
    if (wrappers.isEmpty) return child;
    Object? json;
    var w = child;
    // 先装的在外层：从最里面一层往外包。
    for (final (plugin, wrapper) in wrappers.reversed) {
      final inner = w;
      try {
        switch (wrapper) {
          case final WidgetWrapper<D> f:
            w = f(context, data, inner);
          case final JsWrapper js:
            final tree = js.render(json ??= point.toJson(data));
            if (tree is Map) {
              final props = json;
              w = _JsTree(tree: tree, original: inner, send: (h, [v]) => js.event(props, h, v));
            }
        }
      } on Object catch (e) {
        // 停用会改内核，放到这一帧之后。
        scheduleMicrotask(() => kernel.reportFailure(plugin, e));
        w = inner;
      }
    }
    return w;
  }
}

/// 把插件交回的树画出来。同一棵树（记住的结果是同一个对象）只转换一次。
class _JsTree extends StatelessWidget {
  const _JsTree({required this.tree, required this.original, required this.send});

  final Map<dynamic, dynamic> tree;
  final Widget original;
  final MiniEventSink send;

  static final _nodes = Expando<MiniNode>();

  @override
  Widget build(BuildContext context) {
    final root = _nodes[tree] ??= miniNodeFromJson(tree);
    return MiniRenderer(send: send, original: (_) => original).build(root);
  }
}

var _nextId = 1;

/// 插件交回的 {t, p, c} 树转成迷你应用的节点。
MiniNode miniNodeFromJson(Map<dynamic, dynamic> m) => MiniNode(
  _nextId++,
  m['t'] as String,
  ((m['p'] as Map?) ?? const {}).cast<String, Object?>(),
  [for (final c in (m['c'] as List?) ?? const []) miniNodeFromJson(c as Map)],
);
