import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassSnapshotSurface;

import 'motion.dart';
import 'page.dart' show barHeight;
import '../debug/render_switches.dart';

/// 页面转场：从右边推进来、退回右边，底下那页往左让出三分之一。
///
/// 返回手势跟手：安卓 14 起，系统返回手势划的过程中会一路报进度（预测性返回）。
/// 划的时候当前页只往右让一小段（最多 [_reach] 屏宽），底下那页露出一条边，够看
/// 清退回哪一页又不分心；松手时系统说返回就从那里接着退完，说取消就弹回来。点返
/// 回键、按系统的三键返回仍是一段完整的退出动画。
///
/// 转场本身照用 [CupertinoPageTransitionsBuilder]：手势进行中它按线性跟手，平时
/// 按自己的曲线走；左边缘往右划的那个返回手势它也自带，给不用手势导航的人。
class RucPageTransitionsBuilder extends PageTransitionsBuilder {
  const RucPageTransitionsBuilder();

  static const _base = CupertinoPageTransitionsBuilder();

  @override
  Duration get transitionDuration => _base.transitionDuration;

  @override
  Duration get reverseTransitionDuration => _base.reverseTransitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      _PredictiveBack(
        route: route,
        child: _Dimmed(
          route: route,
          secondaryAnimation: secondaryAnimation,
          // 快照包在横推里面：让位位移由外层带动，被盖住的那页本身拍成单张图，避免
          // 转场期间底页的渐进模糊与液态玻璃每帧重拷整屏。
          child: _base.buildTransitions(
            route,
            context,
            animation,
            secondaryAnimation,
            _FrozenWhileCovered(
              animation: secondaryAnimation,
              allow: route.allowSnapshotting,
              child: child,
            ),
          ),
        ),
      );
}

/// 被新页面盖住的那页压暗多少：浅色一层薄的，深色底本来就暗，要更重才看得出。
const _dimLight = 0.12;
const _dimDark = 0.40;

/// 底下那页随上面一页推进来逐渐压暗，退回时逐渐亮回来，层级一眼看得出。
///
/// 跟着 [secondaryAnimation] 走：手势中线性跟手（返回手势只露一条边时，那条边
/// 是暗的，松手才亮回来），平时用和横推同一条曲线，压暗和位移同步。
class _Dimmed extends StatefulWidget {
  const _Dimmed({
    required this.route,
    required this.secondaryAnimation,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_Dimmed> createState() => _DimmedState();
}

class _DimmedState extends State<_Dimmed> {
  late CurvedAnimation _curved = _curve();

  CurvedAnimation _curve() => CurvedAnimation(
        parent: widget.secondaryAnimation,
        curve: Curves.linearToEaseOut,
        reverseCurve: Curves.easeInToLinear,
      );

  @override
  void didUpdateWidget(_Dimmed old) {
    super.didUpdateWidget(old);
    if (old.secondaryAnimation != widget.secondaryAnimation) {
      _curved.dispose();
      _curved = _curve();
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final gesture = widget.route.navigator?.userGestureInProgress ?? false;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: FadeTransition(
              opacity: gesture ? widget.secondaryAnimation : _curved,
              child: ColoredBox(
                color: Colors.black.withValues(alpha: dark ? _dimDark : _dimLight),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 上面一页推进来、退出去（含返回手势）期间，把被盖住的这一页拍成单张图来移动或缩放，
/// 动画停下后恢复活页。
///
/// 内部套一层 [GlassSnapshotSurface]：快照是在与外层位移动画无关的本地 `(0, 0)` 离屏层
/// 里光栅化的，液态玻璃与渐进模糊在拍照时改以该层为坐标系原点，避免在 pop 起始偏移位置
/// 拍照时玻璃错位。含平台视图（如 WebView）时按 [SnapshotMode.permissive] 自动退回活画。
class _FrozenWhileCovered extends StatefulWidget {
  const _FrozenWhileCovered({
    required this.animation,
    required this.allow,
    required this.child,
  });

  final Animation<double> animation;
  final bool allow;
  final Widget child;

  @override
  State<_FrozenWhileCovered> createState() => _FrozenWhileCoveredState();
}

class _FrozenWhileCoveredState extends State<_FrozenWhileCovered> {
  final _snapshot = SnapshotController();
  bool _active = false;

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onStatus);
    _sync(widget.animation.status, rebuild: false);
  }

  @override
  void didUpdateWidget(_FrozenWhileCovered old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation) {
      old.animation.removeStatusListener(_onStatus);
      widget.animation.addStatusListener(_onStatus);
    }
    _sync(widget.animation.status, rebuild: false);
  }

  void _onStatus(AnimationStatus status) => _sync(status);

  void _sync(AnimationStatus status, {bool rebuild = true}) {
    final next = widget.allow && status.isAnimating;
    if (next == _active) return;
    _active = next;
    _snapshot.allowSnapshotting = next;
    if (rebuild && mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatus);
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SnapshotWidget(
        controller: _snapshot,
        mode: SnapshotMode.permissive,
        autoresize: true,
        child: GlassSnapshotSurface(
          active: _active,
          child: widget.child,
        ),
      );
}

/// 把系统的预测性返回手势接到 [route] 的转场进度上。
class _PredictiveBack extends StatefulWidget {
  const _PredictiveBack({required this.route, required this.child});

  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_PredictiveBack> createState() => _PredictiveBackState();
}

/// 手势划到底时当前页让出的屏宽比例。
const _reach = 1 / 6;

class _PredictiveBackState extends State<_PredictiveBack>
    with WidgetsBindingObserver {
  /// 这一次手势是不是归这一页。
  bool _tracking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final route = widget.route;
    // 只有最上面那页、而且允许手势返回时才接；按键返回不是手势，交给普通的退出。
    if (backEvent.isButtonEvent || !route.isCurrent || !route.popGestureEnabled) {
      return false;
    }
    _tracking = true;
    route.handleStartBackGesture(progress: 1 - _reach * backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_tracking) return;
    widget.route.handleUpdateBackGestureProgress(
        progress: 1 - _reach * backEvent.progress);
  }

  @override
  void handleCancelBackGesture() {
    if (!_tracking) return;
    _tracking = false;
    widget.route.handleCancelBackGesture();
  }

  /// 系统说返回：从手势停下的地方接着退完。
  ///
  /// 不用 [TransitionRoute.handleCommitBackGesture]：它在退出时把进度先拨回满格再
  /// 倒着放，配安卓自己那套缩小的转场没事，配这里的横推就是页面先跳回原位再滑走。
  @override
  void handleCommitBackGesture() {
    if (!_tracking) return;
    _tracking = false;
    final route = widget.route;
    final navigator = route.navigator;
    if (navigator == null) return;
    if (route.isCurrent) navigator.pop();
    // 剩下的路按转场令牌走：一出手就快、减速出屏。照默认的线性倒放，五百毫秒匀速
    // 挪大半屏，显得拖沓。
    final duration = Motion.of(context, Motion.page);
    // ignore: invalid_use_of_protected_member
    final controller = route.controller;
    if (controller != null && controller.value > 0) {
      if (duration == Duration.zero) {
        controller.value = 0;
      } else {
        controller.animateBack(0, duration: duration, curve: Motion.pageCurve);
      }
    }
    final animation = route.animation;
    if (animation == null || !animation.isAnimating) {
      navigator.didStopUserGesture();
      return;
    }
    // 手势结束的标记等页面退完再撤：转场在手势中按线性走，撤早了剩下那段会换
    // 成曲线，中途顿一下。
    late final AnimationStatusListener done;
    done = (status) {
      if (status.isAnimating) return;
      animation.removeStatusListener(done);
      navigator.didStopUserGesture();
    };
    animation.addStatusListener(done);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 从一个圆钮展开成整页：新页面从圆钮的圆心起，以圆形裁切长到盖满全屏；底下那页同
/// 时以圆钮为中心缩到 [_revealScale] 并压暗。返回时原路收回圆钮。
///
/// 交代「这一页就是那颗圆钮打开的」，与横推进来的二级页区分开：助手不是某一页的下
/// 一级，是随时叫得出来的一层。底下那页怎么动由这一页给（[delegatedTransition]），
/// 它自己的横推让位换掉。盖在这一页上面的二级页（设置）照常横推，这一页照常往左
/// 让、压暗，交给主题里的转场。减少动态效果时直接切换。
class RucRevealRoute<T> extends _GrowingRoute<T> {
  RucRevealRoute({required super.builder, required super.origin, super.settings});

  @override
  Widget grow(BuildContext context, Animation<double> animation, Widget child) =>
      _CircleReveal(animation: animation, center: origin.center, from: origin.shortestSide / 2, child: child);
}

/// 从一张卡片展开成整页，返回时收回那张卡：卡片的边长到屏幕的边，里面的内容淡入、同时升到自己的位置。
class RucExpandRoute<T> extends _GrowingRoute<T> {
  RucExpandRoute({required super.builder, required super.origin, this.radius = 0, super.settings});

  /// [context] 那一块现在的位置。
  static Rect originOf(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// 卡片的圆角。
  final double radius;

  @override
  Widget grow(BuildContext context, Animation<double> animation, Widget child) =>
      _CardExpand(animation: animation, origin: origin, radius: radius, child: child);
}

/// 从页面上的一处长成整页的路由，返回时收回去。减少动态效果时直接切换。
abstract class _GrowingRoute<T> extends PageRoute<T> {
  _GrowingRoute({required this.builder, required this.origin, super.settings});

  final WidgetBuilder builder;

  /// 从屏幕上哪一处长出来。返回时收回这里，所以取的是按下那一刻的位置。
  final Rect origin;

  /// 还没长满时怎么画。
  Widget grow(BuildContext context, Animation<double> animation, Widget child);

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  /// 减少动态效果时直接切换，不空等这段时间：等转场走完才做的事（Remi 打招呼）不会晚半拍。
  @override
  Duration get transitionDuration => switch (navigator) {
        final navigator? => Motion.of(navigator.context, Motion.reveal),
        null => Motion.reveal,
      };

  @override
  Duration get reverseTransitionDuration => transitionDuration;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      builder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final revealed = Motion.reduced(context) || !DebugRender.revealClip.value
        ? child
        : grow(context, animation, child);
    // 只借主题转场里「被盖住时」的那一半：进来的那一半已经是展开，给它一个停在终点的动画。
    return Theme.of(context)
        .pageTransitionsTheme
        .buildTransitions(this, context, kAlwaysCompleteAnimation, secondaryAnimation, revealed);
  }

  @override
  DelegatedTransitionBuilder? get delegatedTransition => _recede;

  Widget? _recede(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    bool allowSnapshotting,
    Widget? child,
  ) {
    if (Motion.reduced(context) || !DebugRender.recede.value) return child;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final center = origin.center;
    return _Paced(
      animation: secondaryAnimation,
      builder: (context, t, child) {
        final scale = DebugRender.recedeScale.value ? 1 - (1 - _revealScale) * t : 1.0;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Transform(
              transform: Matrix4.identity()
                ..translateByDouble(center.dx, center.dy, 0, 1)
                ..scaleByDouble(scale, scale, 1, 1)
                ..translateByDouble(-center.dx, -center.dy, 0, 1),
              child: child,
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(
                    alpha: DebugRender.recedeDim.value ? (dark ? _dimDark : _dimLight) * t : 0,
                  ),
                ),
              ),
            ),
          ],
        );
      },
      child: child == null
          ? null
          : _FrozenWhileCovered(
              animation: secondaryAnimation,
              allow: allowSnapshotting,
              child: child,
            ),
    );
  }
}

/// 底下那页缩到多大。
const _revealScale = 0.94;

/// 按转场曲线走：展开、收回都是一出手就快、落点前慢下来。返回手势划着的时候线性跟手。
///
/// 曲线对象一直留着：展开到一半按返回，它沿用原来那条往回走，裁切与缩放接得上。每帧按方向
/// 现挑一条曲线，掉头那一帧会跳。
class _Paced extends StatefulWidget {
  const _Paced({required this.animation, required this.builder, this.child});

  final Animation<double> animation;
  final Widget Function(BuildContext context, double t, Widget? child) builder;
  final Widget? child;

  @override
  State<_Paced> createState() => _PacedState();
}

class _PacedState extends State<_Paced> {
  late CurvedAnimation _curve = _make();

  CurvedAnimation _make() =>
      CurvedAnimation(parent: widget.animation, curve: Motion.pageCurve, reverseCurve: Motion.backCurve);

  @override
  void didUpdateWidget(_Paced old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    _curve.dispose();
    _curve = _make();
  }

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.animation,
        builder: (context, child) {
          final gesture = Navigator.maybeOf(context)?.userGestureInProgress ?? false;
          return widget.builder(context, gesture ? widget.animation.value : _curve.value, child);
        },
        child: widget.child,
      );
}

/// 以 [center] 为圆心的圆形裁切，半径从 [from] 长到盖住整个区域的最远一角。
class _CircleReveal extends StatelessWidget {
  const _CircleReveal({required this.animation, required this.center, required this.from, required this.child});

  final Animation<double> animation;
  final Offset center;
  final double from;
  final Widget child;

  @override
  Widget build(BuildContext context) => _Paced(
        animation: animation,
        builder: (context, t, child) {
          // 停在终点时不裁：裁切层每帧都要合成，展开完了就不要它。层级不变，只换裁切
          // 方式：换成别的父级，整页会被拆掉重建。
          final done = animation.isCompleted;
          return ClipPath(
            clipper: done ? null : _CircleClipper(center: center, from: from, t: t),
            clipBehavior: done ? Clip.none : Clip.antiAlias,
            child: child,
          );
        },
        child: child,
      );
}

class _CircleClipper extends CustomClipper<Path> {
  const _CircleClipper({required this.center, required this.from, required this.t});

  final Offset center;
  final double from;
  final double t;

  @override
  Path getClip(Size size) {
    final corners = [Offset.zero, Offset(size.width, 0), Offset(0, size.height), Offset(size.width, size.height)];
    final to = corners.map((c) => (c - center).distance).reduce((a, b) => a > b ? a : b);
    final r = from + (to - from) * t;
    return Path()..addOval(Rect.fromCircle(center: center, radius: r));
  }

  @override
  bool shouldReclip(_CircleClipper old) => old.t != t || old.center != center || old.from != from;
}

/// 从 [origin] 那张卡片裁切着长到整页。
class _CardExpand extends StatelessWidget {
  const _CardExpand({required this.animation, required this.origin, required this.radius, required this.child});

  final Animation<double> animation;
  final Rect origin;
  final double radius;
  final Widget child;

  /// 长到这么大时内容已经全显出来，底下那张卡不再透出。收回时也是快到卡片大小才换成卡片。
  static const _shown = Interval(0.04, 0.35);

  @override
  Widget build(BuildContext context) {
    // 页面的标题在顶栏下面，卡片的标题在卡片顶上：从同一处升上去。
    final rise = origin.top - MediaQuery.paddingOf(context).top - barHeight;
    return _Paced(
        animation: animation,
        builder: (context, t, child) {
          // 层级不变，只换各层的值，同 [_CircleReveal]。
          final done = animation.isCompleted;
          return ClipPath(
            clipper: done ? null : _CardClipper(origin: origin, radius: radius, t: t),
            clipBehavior: done ? Clip.none : Clip.antiAlias,
            child: Opacity(
              opacity: done ? 1 : _shown.transform(t),
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Transform.translate(
                  offset: Offset(0, done ? 0 : rise * (1 - t)),
                  child: child,
                ),
              ),
            ),
          );
        },
        child: child,
      );
  }
}

class _CardClipper extends CustomClipper<Path> {
  const _CardClipper({required this.origin, required this.radius, required this.t});

  final Rect origin;
  final double radius;
  final double t;

  @override
  Path getClip(Size size) => Path()
    ..addRRect(RRect.fromRectAndRadius(Rect.lerp(origin, Offset.zero & size, t)!, Radius.circular(radius * (1 - t))));

  @override
  bool shouldReclip(_CardClipper old) => old.t != t || old.origin != origin || old.radius != radius;
}
