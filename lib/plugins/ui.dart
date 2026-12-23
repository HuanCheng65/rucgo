/// 插件改界面有两种：往空位（[SlotPoint]）里放东西，应用里写 `fill`；包住一个组件（[WrapPoint]），
/// 应用里写 `wrap`，拿到它的数据和原来的样子（Original），交回新的样子。
///
/// 列表里的一条、课表上的一块（[ItemPoint]）两种都能用：里面有几个固定的空位（[ItemSlots]），由
/// App 给加的东西让出地方；`<Original name="…" dimmed />` 能改上面写的字和样子。
///
/// - Dart 插件（App 自带）交 Flutter widget（[WidgetWrapper]）。
/// - JS 插件交一棵迷你应用的界面树，用迷你应用的渲染器画，`Original` 节点画成原来的组件。
///   在 build 里同步算（本线程 QuickJS + 按读过的字段记住结果），不会先闪一下原样。
///
/// 兜底：插件出错、超时、挪到后台了（后台的结果没法在 build 里同步拿到），这一层就画原样；
/// 连续出错 3 次由内核停用。
library;

import 'dart:async';
import 'dart:convert' show jsonEncode;

import 'package:flutter/widgets.dart';

import '../design/tokens.dart';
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

/// 列表里的一条、课表上的一块：里面有空位，写着的字能改。
class ItemPoint<D> extends WrapPoint<D> {
  const ItemPoint(super.name, {required super.toJson, super.describe, super.type, this.edits = const []});

  /// `<Original />` 上能改的字段。只改这里显示的，不改数据。
  final List<String> edits;
}

/// `<Original />` 上每一种 [ItemPoint] 都能给的：变淡、划掉标题。
const originalLooks = {'dimmed', 'struck'};

/// `<Original />` 上写的 [props] 里，和交给应用的 [json] 不一样的那些（`{...lesson}` 整份铺开时，没改的不算）。
Map<String, Object?> originalChanges(Object? json, Map<String, Object?> props) => {
  for (final MapEntry(:key, :value) in props.entries)
    if (key != 'flex' && key != 'key' && !(json is Map && json.containsKey(key) && _same(json[key], value))) key: value,
};

bool _same(Object? a, Object? b) => a == b || ((a is Map || a is List) && jsonEncode(a) == jsonEncode(b));

/// 一条里面的几个空位，每种样子的列表项都用这同一套名字：标题后面、说明下面、右上角。
class ItemSlots<D> {
  ItemSlots(String item, ItemPoint<D> like, String what, {bool corner = false})
    : afterTitle = SlotPoint(
        '$item.after-title@1',
        place: SlotPlace.inline,
        toJson: like.toJson,
        type: like.type,
        describe: '$what的标题后面：一个 Badge、图标或几个字。',
      ),
      belowInfo = SlotPoint(
        '$item.below-info@1',
        place: SlotPlace.below,
        toJson: like.toJson,
        type: like.type,
        describe: '$what里面，接在原来的说明下面：一两行字、几个 Badge。',
      ),
      topRight = corner
          ? SlotPoint(
              '$item.top-right@1',
              place: SlotPlace.inline,
              toJson: like.toJson,
              type: like.type,
              describe: '$what的右上角：一个小图标或一两个字。',
            )
          : null;

  final SlotPoint<D> afterTitle;
  final SlotPoint<D> belowInfo;
  final SlotPoint<D>? topRight;

  List<SlotPoint<D>> get all => [afterTitle, belowInfo, ?topRight];
}

/// 画一条时要用的：空位、应用在 `<Original />` 上改了什么。没有应用改它时每样都是原样。
class PluginItem<D> {
  const PluginItem(this.slots, this.data, this.changes);

  final ItemSlots<D> slots;
  final D data;
  final Map<String, Object?> changes;

  /// 应用把 [field] 改成了别的字就用它的。
  String text(String field, String original) => switch (changes[field]) {
    final String s => s,
    final num n => '$n',
    _ => original,
  };

  /// 课程的颜色改成了哪一种（色板里第几个）。
  int? get course => courseTone(changes['color']);

  /// 标题的样子：划掉的加一条线。
  TextStyle title(TextStyle style) =>
      changes['struck'] == true ? style.copyWith(decoration: TextDecoration.lineThrough, decorationColor: style.color) : style;

  /// 标题后面跟着应用加的东西；标题照旧换行，没有应用加时就是 [title]。
  Widget withAfterTitle(BuildContext context, Widget title, {Color? ink}) => switch (titleEnd(context, ink: ink)) {
    final end? => Row(mainAxisSize: MainAxisSize.min, children: [Flexible(child: title), end]),
    null => title,
  };

  /// 标题后面的空位；没有应用用它时为 null。
  Widget? titleEnd(BuildContext context, {Color? ink}) => !PluginSlot.used(context, slots.afterTitle)
      ? null
      : ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: afterTitle(ink: ink, padding: const EdgeInsets.only(left: Gap.s)),
        );

  Widget afterTitle({Color? ink, EdgeInsets padding = EdgeInsets.zero, bool small = false}) =>
      _slot(slots.afterTitle, ink, padding, small);

  Widget belowInfo({Color? ink, EdgeInsets padding = const EdgeInsets.only(top: Gap.xs), bool small = false}) =>
      _slot(slots.belowInfo, ink, padding, small);

  Widget topRight({Color? ink, EdgeInsets padding = EdgeInsets.zero, bool small = false}) =>
      _slot(slots.topRight!, ink, padding, small);

  /// [ink] 是这一条的字色，应用加的字没写颜色时用它；[small] 是周网格那样小的地方。
  Widget _slot(SlotPoint<D> point, Color? ink, EdgeInsets padding, bool small) => MiniInk(
    ink: ink,
    role: small ? MiniInkRole.cell : MiniInkRole.meta,
    child: PluginSlot(point: point, data: data, padding: padding),
  );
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

  /// 一条里面，和标题同一行或在角上：横着排。
  inline,

  /// 一条里面，接在说明下面：竖着排，靠左。
  below;

  /// 在一条里面：只放得下小东西。
  bool get small => this == inline || this == below;
}

/// 页面里放一个空位。
class PluginSlot<D> extends StatelessWidget {
  const PluginSlot({super.key, required this.point, required this.data, this.padding = EdgeInsets.zero});

  final SlotPoint<D> point;
  final D data;

  /// 真的有东西放进来时才留的边。
  final EdgeInsets padding;

  /// 有没有应用往 [point] 里放东西：空着也要占地方的页面用，没有时不留。
  static bool used(BuildContext context, SlotPoint<Object?> point) =>
      context.dependOnInheritedWidgetOfExactType<_PluginScope>()?.notifier?.kernel.wrappers(point.name).isNotEmpty ?? false;

  @override
  Widget build(BuildContext context) => PluginWrap(point: point, data: data, slotPadding: padding, child: const SizedBox.shrink());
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
  const PluginWrap({
    super.key,
    required this.point,
    required this.data,
    required Widget this.child,
    this.controller,
    this.rowInset,
    this.slotPadding = EdgeInsets.zero,
  }) : slots = null,
       builder = null,
       onOpen = null;

  /// 列表里的一条：里面有空位 [slots]，由 [builder] 画。[onOpen] 是点它时打开的详情，应用整个重画的也能打开。
  const PluginWrap.item({
    super.key,
    required ItemPoint<D> this.point,
    required ItemSlots<D> this.slots,
    required this.data,
    required Widget Function(BuildContext context, PluginItem<D> item) this.builder,
    this.rowInset,
    this.onOpen,
  }) : child = null,
       controller = null,
       slotPadding = EdgeInsets.zero;

  final WrapPoint<D> point;
  final D data;
  final Widget? child;
  final ItemSlots<D>? slots;
  final Widget Function(BuildContext context, PluginItem<D> item)? builder;
  final VoidCallback? onOpen;
  final ScrollController? controller;
  final EdgeInsets slotPadding;

  /// 包的是列表里的一行时，行里的字从左边多远开始：应用加在它上面、下面的小块照这个对齐。
  final double? rowInset;

  /// 最里面：App 原来的样子，带上应用在 `<Original />` 上改的。
  Widget _original(Map<String, Object?> changes) {
    final builder = this.builder;
    final Widget w = builder == null
        ? child!
        : Builder(builder: (context) => builder(context, PluginItem(slots!, data, changes)));
    return changes['dimmed'] == true ? Opacity(opacity: 0.5, child: w) : w;
  }

  @override
  Widget build(BuildContext context) {
    final kernel = context.dependOnInheritedWidgetOfExactType<_PluginScope>()?.notifier?.kernel;
    final wrappers = kernel?.wrappers(point.name) ?? const [];
    if (kernel == null || wrappers.isEmpty) return _original(const {});
    final json = point.toJson(data);
    if (point case final SlotPoint<D> slot) {
      // 空位里几个应用各放各的，依次排开。
      final filled = [
        for (final w in wrappers) ?_layer(context, kernel, w, json, slot.place, (_) => _original(const {})),
      ];
      if (filled.isEmpty) return child!;
      final Widget all = switch (slot.place) {
        _ when filled.length == 1 => filled.single,
        SlotPlace.inline => Wrap(
          spacing: Gap.xs,
          runSpacing: Gap.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: filled,
        ),
        SlotPlace.below => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Gap.xs,
          children: filled,
        ),
        _ => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: filled),
      };
      return slotPadding == EdgeInsets.zero ? all : Padding(padding: slotPadding, child: all);
    }
    // 先装的在外层；外层在 <Original /> 上改的，里面一层拿到的就是改过的数据。
    Widget from(BuildContext context, int i, Object? json, Map<String, Object?> changes) {
      for (; i < wrappers.length; i++) {
        final next = i + 1;
        final made = _layer(context, kernel, wrappers[i], json, null, (props) {
          final changed = originalChanges(json, props);
          if (changed.isEmpty && next == wrappers.length) return _original(changes);
          return Builder(
            builder: (context) => from(
              context,
              next,
              changed.isEmpty || json is! Map ? json : {...json, ...changed},
              {...changes, ...changed},
            ),
          );
        });
        if (made != null) return made;
      }
      return _original(changes);
    }

    return from(context, 0, json, const {});
  }

  /// 一个插件画的这一层；它不画、画不出来时为 null。[inner] 是里面一层，收 `<Original />` 上写的。
  Widget? _layer(
    BuildContext context,
    Kernel kernel,
    (Plugin, Object) entry,
    Object? json,
    SlotPlace? slot,
    Widget Function(Map<String, Object?> props) inner,
  ) {
    final (plugin, wrapper) = entry;
    try {
      switch (wrapper) {
        case final WidgetWrapper<D> f:
          return f(context, data, inner(const {}));
        case final LiveWrapper live:
          return live.build(
            json,
            inner(const {}),
            controller: controller,
            failed: (e) => scheduleMicrotask(() => kernel.reportFailure(plugin, e)),
          );
        case final JsWrapper js:
          final tree = js.render(json);
          if (tree is! Map) return null;
          return _JsTree(
            tree: tree,
            original: inner,
            slot: slot,
            rowInset: rowInset,
            send: (h, [v]) => h == originalOpen ? onOpen?.call() : js.event(context, json, h, v),
          );
      }
    } on Object catch (e) {
      // 停用会改内核，放到这一帧之后。
      scheduleMicrotask(() => kernel.reportFailure(plugin, e));
    }
    return null;
  }
}

/// `onPress={Original.open}` 在树里的编号（SDK 的 handlersIn）：打开 App 原来的详情。
const originalOpen = -1;

/// 把插件交回的树画出来。同一棵树（记住的结果是同一个对象）只转换一次。
class _JsTree extends StatefulWidget {
  const _JsTree({required this.tree, required this.original, required this.send, this.slot, this.rowInset});

  final Map<dynamic, dynamic> tree;
  final Widget Function(Map<String, Object?> props) original;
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
      original: (n) => widget.original(n.props),
      rowInset: widget.rowInset,
      motions: _motions,
    );
    return switch (widget.slot) {
      null || SlotPlace.bare => renderer.build(root),
      SlotPlace.card => renderer.inCard(root),
      SlotPlace.inline => renderer.small(root, across: true),
      SlotPlace.below => renderer.small(root, across: false),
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
