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

import '../miniapp/motion_values.dart';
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

/// 页面里的一个空位：几个应用都往里放时依次排开，谁也不会挡掉谁。
///
/// 每个应用拿到的 Original 都是空的，交回 null 就什么都不放。
class SlotPoint<D> extends WrapPoint<D> {
  const SlotPoint(super.name, {required super.toJson, super.describe, super.type, this.place = SlotPlace.bare});

  final SlotPlace place;
}

/// 空位在哪：决定应用交回的行、分组、按钮照哪种样子画，左右与上下留多少。
enum SlotPlace {
  /// 位置自己留好了边。
  bare,

  /// 底部面板里，与面板的分组同一种样子。
  sheet,

  /// 页面里，与页面的分组同一种样子。
  page,

  /// 一张卡片里面，接在原来的内容下面。
  card,
}

/// 页面里放一个空位。
class PluginSlot<D> extends StatelessWidget {
  const PluginSlot({super.key, required this.point, required this.data});

  final SlotPoint<D> point;
  final D data;

  /// 有没有应用往 [point] 里放东西：空着也要占地方的页面用，没有时不留。
  static bool used(BuildContext context, SlotPoint<Object?> point) =>
      context.dependOnInheritedWidgetOfExactType<_PluginScope>()?.notifier?.kernel.wrappers(point.name).isNotEmpty ?? false;

  @override
  Widget build(BuildContext context) => PluginWrap(point: point, data: data, child: const SizedBox.shrink());
}

/// App 的一个整页。名字是 `page.<编号>@1`，编号与服务页的功能、`page.open` 的一致。
///
/// 页面都经 [of] 打开，插件可以整页替换或包住。迷你应用接管页面时，那一页是活的应用界面（有
/// 自己的状态、能调能力），与它自己的界面共用一份引擎，见 miniapp_page.dart；页面里的小块仍是
/// 纯函数，在 build 里当场算。
class PagePoint<D> extends WrapPoint<D> {
  const PagePoint(super.name, {required super.toJson, super.describe, super.type});

  /// 打开这一页用的组件：[page] 是原来的页面，被整页替换时不会建出来，也就不取数。
  /// [controller] 是外壳给的滚动控制器（再点一次底栏回顶部）。
  Widget of(Widget page, {required D data, ScrollController? controller}) =>
      PluggedPage<D>(point: this, data: data, controller: controller, child: page);
}

/// 不带数据的页面。
class PlainPage extends PagePoint<void> {
  const PlainPage(super.name, {super.describe}) : super(toJson: _nothing);

  static Object? _nothing(void _) => null;

  Widget call(Widget page, {ScrollController? controller}) => of(page, data: null, controller: controller);
}

/// 一个整页，外面可能有插件。装、停插件时原来的页面留着自己的状态。
class PluggedPage<D> extends StatefulWidget {
  const PluggedPage({super.key, required this.point, required this.data, required this.child, this.controller});

  final PagePoint<D> point;
  final D data;
  final Widget child;
  final ScrollController? controller;

  @override
  State<PluggedPage<D>> createState() => _PluggedPageState<D>();
}

class _PluggedPageState<D> extends State<PluggedPage<D>> {
  final _original = GlobalKey();

  @override
  Widget build(BuildContext context) => PluginWrap<D>(
    point: widget.point,
    data: widget.data,
    controller: widget.controller,
    child: KeyedSubtree(key: _original, child: widget.child),
  );
}

/// 不在 build 里当场算、自己是一个活界面的包装（迷你应用接管的整页）。
abstract interface class LiveWrapper {
  /// [original] 是里面一层；出错时画它，并交给 [failed]。
  Widget build(Object? data, Widget original, {ScrollController? controller, required void Function(Object) failed});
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
  const PluginWrap({super.key, required this.point, required this.data, required this.child, this.controller, this.rowInset});

  final WrapPoint<D> point;
  final D data;
  final Widget child;
  final ScrollController? controller;

  /// 包的是列表里的一行时，行里的字从左边多远开始：应用加在它上面、下面的小块照这个对齐。
  final double? rowInset;

  @override
  Widget build(BuildContext context) {
    final kernel = context.dependOnInheritedWidgetOfExactType<_PluginScope>()?.notifier?.kernel;
    if (kernel == null) return child;
    final wrappers = kernel.wrappers(point.name);
    if (wrappers.isEmpty) return child;
    Object? json;
    var w = child;
    final slot = switch (point) { final SlotPoint<D> p => p.place, _ => null };
    // 空位里几个应用各放各的，最后依次排开。
    final filled = <Widget>[];
    // 先装的在外层：从最里面一层往外包。
    for (final (plugin, wrapper) in wrappers.reversed) {
      final inner = slot == null ? w : child;
      Widget? made;
      try {
        switch (wrapper) {
          case final WidgetWrapper<D> f:
            made = f(context, data, inner);
          case final LiveWrapper live:
            made = live.build(
              json ??= point.toJson(data),
              inner,
              controller: controller,
              failed: (e) => scheduleMicrotask(() => kernel.reportFailure(plugin, e)),
            );
          case final JsWrapper js:
            final tree = js.render(json ??= point.toJson(data));
            if (tree is Map) {
              final props = json;
              made = _JsTree(tree: tree, original: inner, slot: slot, rowInset: rowInset, send: (h, [v]) => js.event(context, props, h, v));
            }
        }
      } on Object catch (e) {
        // 停用会改内核，放到这一帧之后。
        scheduleMicrotask(() => kernel.reportFailure(plugin, e));
        continue;
      }
      if (made == null) continue;
      slot == null ? w = made : filled.insert(0, made);
    }
    if (filled.length == 1) return filled.single;
    if (filled.isNotEmpty) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: filled);
    }
    return w;
  }
}

/// 把插件交回的树画出来。同一棵树（记住的结果是同一个对象）只转换一次。
class _JsTree extends StatefulWidget {
  const _JsTree({required this.tree, required this.original, required this.send, this.slot, this.rowInset});

  final Map<dynamic, dynamic> tree;
  final Widget original;
  final MiniEventSink send;
  final SlotPlace? slot;
  final double? rowInset;

  @override
  State<_JsTree> createState() => _JsTreeState();
}

class _JsTreeState extends State<_JsTree> {
  static final _nodes = Expando<MiniNode>();
  final _motions = MiniMotions();

  @override
  void dispose() {
    _motions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final root = _nodes[widget.tree] ??= miniNodeFromJson(widget.tree);
    final renderer = MiniRenderer(
      send: widget.send,
      original: (_) => widget.original,
      rowInset: widget.rowInset,
      motions: _motions,
    );
    return switch (widget.slot) {
      null || SlotPlace.bare => renderer.build(root),
      SlotPlace.card => renderer.inCard(root),
      final slot => renderer.pieces(root, sheet: slot == SlotPlace.sheet),
    };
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
