import 'package:flutter/material.dart';

import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';

/// 一块磁贴实际拿到几格宽、几格高。内容按它排，不分固定的几档。
///
/// 几种形状各有各的排法：
/// - **一格**（1×1）：一个数，或者图标加名字。
/// - **一行**（高 1、宽过 1）：一行说完，宽了就多带一点。
/// - **细长**（宽 1、高过 1）：竖着排。
/// - **方块**（宽 2、高 2 以上）：一个大数或一件事。
/// - **宽块**（宽 3 以上、高 2 以上）：一张清单，高多少就列多少行。
class TileExtent {
  const TileExtent(this.w, this.h);

  final int w;
  final int h;

  bool get single => w == 1 && h == 1;
  bool get row => h == 1 && w > 1;
  bool get tall => w == 1 && h > 1;
  bool get block => w == 2 && h >= 2;
  bool get wide => w >= 3 && h >= 2;
}

/// 一块磁贴此刻有多要紧。
///
/// - **平常**：白底，就是平时的样子。
/// - **注意**：值得留意但不急，标签变成人大红。
/// - **紧急**：现在就该处理，整块反色（见 [RucColors.inverse]）。红色留给余额，
///   紧急不用红底。
///
/// 叠放总是翻到最要紧的那一层。
enum TileLevel { calm, attention, urgent }

/// 这块磁贴此刻的轻重，由网格给出；磁贴里的标签据此换样子。
class TileLevelScope extends InheritedWidget {
  const TileLevelScope({super.key, required this.level, required super.child});

  final TileLevel level;

  static TileLevel? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TileLevelScope>()?.level;

  static TileLevel of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<TileLevelScope>();
    if (scope == null) throw StateError('磁贴要放在网格（TileBoard）里，网格给出它的轻重');
    return scope.level;
  }

  @override
  bool updateShouldNotify(TileLevelScope old) => level != old.level;
}

/// 点磁贴做什么。由网格给，磁贴里的 [TileSurface] 拿来接住点按并画出水波纹。
///
/// 编辑时为空：那时按下去是拖动，不是打开。
class TileTap extends InheritedWidget {
  const TileTap({super.key, required this.onTap, required super.child});

  final VoidCallback? onTap;

  static VoidCallback? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TileTap>()?.onTap;

  @override
  bool updateShouldNotify(TileTap oldWidget) => onTap != oldWidget.onTap;
}

/// 磁贴的底。颜色由各磁贴定：余额是人大红，下一节课用这门课的颜色。
///
/// 一块磁贴里可以有不止一块底（日程是「下一件」与「之后的」两块），每块都接点按，
/// 点哪块都是打开这块磁贴。
///
/// 放在叠放里时，把自己的颜色报给 [TileBackdrop]：叠放底下的小点压在哪块底上，
/// 就按那块的深浅取色。
class TileSurface extends StatefulWidget {
  const TileSurface({
    super.key,
    this.color,
    this.padding = const EdgeInsets.all(Gap.l + 2),
    required this.child,
  });

  final Color? color;
  final EdgeInsets padding;
  final Widget child;

  @override
  State<TileSurface> createState() => _TileSurfaceState();
}

class _TileSurfaceState extends State<TileSurface> {
  TileBackdropController? _backdrop;

  // 离开树（叠放翻页时被回收、拖动时换位置）就先撤下，回来时 build 会再报。
  @override
  void deactivate() {
    _backdrop?.forget(this);
    _backdrop = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.colors.surface;
    final backdrop = TileBackdrop.maybeOf(context);
    if (backdrop != _backdrop) {
      _backdrop?.forget(this);
      _backdrop = backdrop;
    }
    backdrop?.report(this, color);
    final tap = TileTap.of(context);
    final darkSurface =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark;
    return RucPressScale(
      scale: 0.97,
      enabled: tap != null,
      child: Material(
        color: color,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          highlightColor: (darkSurface ? Colors.white : Colors.black)
              .withValues(alpha: darkSurface ? 0.14 : 0.08),
          onTap: tap,
          child: Padding(padding: widget.padding, child: widget.child),
        ),
      ),
    );
  }
}

/// 叠放一层里各块底的颜色。
///
/// 每层的底色由磁贴自己定（余额红底、课程色、紧急时反色），叠放的小点画在外面，
/// 只能问这一层：某一点底下是什么颜色。
class TileBackdropController extends ChangeNotifier {
  final _surfaces = <State, Color>{};

  /// 这一层的根，块的位置相对它来量。由 [TileBackdrop] 设。
  State? _page;

  /// 这一层此刻的大小；还没排好时为 null。
  Size? get size => switch (_page?.context.findRenderObject()) {
        final RenderBox box when box.hasSize => box.size,
        _ => null,
      };

  bool _pending = false;

  void report(State surface, Color color) {
    if (_surfaces[surface] == color) return;
    _surfaces[surface] = color;
    _notifyLater();
  }

  void forget(State surface) {
    if (_surfaces.remove(surface) != null) _notifyLater();
  }

  // 报颜色发生在 build 里，建的途中不能通知别人重建，等这一帧画完。
  void _notifyLater() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!_disposed) notifyListeners();
    });
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _surfaces.clear();
    super.dispose();
  }

  /// 这一层上 [point]（相对层的左上角）底下那块底的颜色。没有压在任何一块上时，
  /// 取第一块的；一块都没有返回 null。
  Color? colorAt(Offset point) {
    final root = _page?.context.findRenderObject();
    if (root is RenderBox && root.attached) {
      for (final MapEntry(key: surface, value: color) in _surfaces.entries.toList().reversed) {
        final box = surface.mounted ? surface.context.findRenderObject() : null;
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final rect = box.localToGlobal(Offset.zero, ancestor: root) & box.size;
        if (rect.contains(point)) return color;
      }
    }
    return _surfaces.values.firstOrNull;
  }
}

/// 叠放的一层：里面的 [TileSurface] 把颜色报给 [controller]，位置相对这里量。
class TileBackdrop extends StatefulWidget {
  const TileBackdrop({super.key, required this.controller, required this.child});

  final TileBackdropController controller;
  final Widget child;

  static TileBackdropController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BackdropScope>()?.controller;

  @override
  State<TileBackdrop> createState() => _TileBackdropState();
}

class _TileBackdropState extends State<TileBackdrop> {
  @override
  void initState() {
    super.initState();
    widget.controller._page = this;
  }

  @override
  void didUpdateWidget(TileBackdrop old) {
    super.didUpdateWidget(old);
    if (old.controller._page == this) old.controller._page = null;
    widget.controller._page = this;
  }

  @override
  void activate() {
    super.activate();
    widget.controller._page = this;
  }

  @override
  void deactivate() {
    if (widget.controller._page == this) widget.controller._page = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) =>
      _BackdropScope(controller: widget.controller, child: widget.child);
}

class _BackdropScope extends InheritedWidget {
  const _BackdropScope({required this.controller, required super.child});

  final TileBackdropController controller;

  @override
  bool updateShouldNotify(_BackdropScope old) => controller != old.controller;
}

/// 磁贴左上角那行小字。
class TileLabel extends StatelessWidget {
  const TileLabel(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.label.copyWith(color: color));
}

/// 一个大数，地方小就缩小，不折行。
class TileFigure extends StatelessWidget {
  const TileFigure(this.child, {super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => FittedBox(
      fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: child);
}

/// 高度定死的磁贴里放一列不定高的东西：放不下的部分裁掉，不报溢出。
///
/// 清单的行数已经按高度算过（见各磁贴里的 `rows`），这里只兜住字号放大之类算不准
/// 的那一点。
class TileClip extends StatelessWidget {
  const TileClip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          maxHeight: double.infinity,
          child: child,
        ),
      );
}
