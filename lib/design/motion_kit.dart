import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../net/disk_image.dart';
import 'motion.dart';
import 'tokens.dart';

/// 几种反复出现的状态变化，各做成一个组件，调用处不再自己拼 AnimatedSwitcher、
/// AnimatedSize 与曲线。时长与曲线都取 [Motion]。

/// 同一块地方换了内容：旧的淡出、新的淡入，叠在一起过渡，不先空一下。
///
/// 只在 [child] 的 key 或类型变了时才过渡；同一种内容换了数值（余额从 12.3 变成
/// 11.8）是原地更新，不闪。要让某次更新也过渡，给 child 换一个 key。
///
/// [fast] 用于即时反馈那一档（按钮里的字换成转圈、清除键出现）：用户刚点完，
/// 等不起一个进出动画。
class RucSwitcher extends StatelessWidget {
  const RucSwitcher({
    super.key,
    required this.child,
    this.fast = false,
    this.scale = false,
    this.alignment = Alignment.topCenter,
    this.glass = false,
  });

  final Widget child;
  final bool fast;

  /// 内容里有高画质玻璃、外面套着 GlassBackdropGroup 时打开：淡入淡出只在动的时候套
  /// 透明度，停下来就拿掉。玻璃库把任何透明度祖先（1 也算）都当成另起一层，那块玻璃
  /// 就不和组里别的玻璃共用读取了。看上去和平常一样。
  final bool glass;

  /// 进来时从 0.92 长到原大：给一个打勾、一枚图标这类小东西，交代「它是新出现
  /// 的」。整块内容不用，大块东西一缩放就晃眼。
  final bool scale;

  /// 新旧两块叠放时怎么对齐。列表里的一段内容顶对齐，按钮里的字居中。
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return AnimatedSwitcher(
      // 减少动态效果时仍然淡入淡出：淡入淡出不是位移，不晕；而硬切会闪一下。
      duration: fast ? Motion.press : Motion.enter,
      reverseDuration: fast ? Motion.press : Motion.exit,
      switchInCurve: fast ? Motion.pressCurve : Motion.enterCurve,
      switchOutCurve: fast ? Motion.pressCurve : Motion.exitCurve,
      // 约束原样交给内容：换成默认的放宽约束，原本被撑满的内容会缩回去。
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.passthrough,
        alignment: alignment,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) {
        final faded = glass
            ? FadeWhileMoving(opacity: animation, child: child)
            : FadeTransition(opacity: animation, child: child);
        if (!scale || reduced) return faded;
        return ScaleTransition(
          scale: Tween(begin: 0.92, end: 1.0).animate(animation),
          child: faded,
        );
      },
      child: child,
    );
  }
}

/// 跟着 [opacity] 淡入淡出，但只在不透明度不到 1 时才真的套一层 [Opacity]。
///
/// 给里面有玻璃的东西用，原因见 [RucSwitcher.glass]。套上、拿掉时子树靠 GlobalKey
/// 原样挪过去，状态不丢。
class FadeWhileMoving extends StatefulWidget {
  const FadeWhileMoving({super.key, required this.opacity, required this.child});

  final Animation<double> opacity;
  final Widget child;

  @override
  State<FadeWhileMoving> createState() => _FadeWhileMovingState();
}

class _FadeWhileMovingState extends State<FadeWhileMoving> {
  final _key = GlobalKey();

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.opacity,
    builder: (context, child) {
      final v = widget.opacity.value;
      return v >= 1 ? child! : Opacity(opacity: v.clamp(0.0, 1.0), child: child);
    },
    child: KeyedSubtree(key: _key, child: widget.child),
  );
}

/// 展开、收起一段内容：高度跟着变，内容同时淡入淡出。
///
/// 收起的时候内容留到动画结束才拆掉——先拆再缩，看到的是一个空框往回收。减少动态
/// 效果时不改高度，只淡入淡出。
/// 内容用 [builder] 给，收着的时候不建。
class RucExpand extends StatefulWidget {
  const RucExpand({super.key, required this.open, required this.builder});

  final bool open;
  final WidgetBuilder builder;

  @override
  State<RucExpand> createState() => _RucExpandState();
}

class _RucExpandState extends State<RucExpand>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.open ? 1 : 0,
    duration: Motion.enter,
    reverseDuration: Motion.exit,
  );

  // 展开、收起都是起步快、落点前慢下来：收起时一点下去立刻有反应。
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.enterCurve,
    reverseCurve: Motion.enterCurve.flipped,
  );

  @override
  void initState() {
    super.initState();
    // 动画彻底收回（isDismissed）时再重建一次，把收着的子树从树上拿掉。
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) setState(() {});
  }

  @override
  void didUpdateWidget(RucExpand old) {
    super.didUpdateWidget(old);
    if (widget.open == old.open) return;
    if (widget.open) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 收着时（open 为假且已完全收回）不建子树；展开或动画途中只建一次、交给
    // AnimatedBuilder.child，避免展开/收起每一帧重跑 widget.builder。
    final child = !widget.open && _controller.isDismissed ? null : widget.builder(context);
    return AnimatedBuilder(
      animation: _controller,
      child: child,
      builder: (context, built) {
        if (built == null || _controller.isDismissed) {
          return const SizedBox(width: double.infinity);
        }
        // 减少动态效果时高度直接到位，只淡入淡出：长高、缩回都是位移。
        if (Motion.reduced(context)) {
          return Opacity(
            opacity: _curve.value,
            child: built,
          );
        }
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: _curve.value,
            child: Opacity(
              // 淡入比长高慢半拍：框先让出地方，字再出来，不会半截字压在框外。
              opacity: const Interval(0.3, 1).transform(_curve.value),
              // 展开以后内容自己又变高变矮（加载中换成了结果），也跟着过渡。
              child: AnimatedSize(
                duration: Motion.of(context, Motion.enter),
                curve: Motion.enterCurve,
                alignment: Alignment.topCenter,
                child: built,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 加载中的转圈，晚一点才出现。
///
/// 大多数请求一两百毫秒就回来了；一上来就转圈，结果是闪一下转圈再闪出内容，比
/// 直接等那一下更显得慢。过了 [delay] 还没回来才淡入。
///
/// 等整页、整块内容的默认 300 毫秒；助手的工具过程行是一句小字，短一些（200）。
class RucDelayedSpinner extends StatefulWidget {
  const RucDelayedSpinner({
    super.key,
    this.size = 18,
    this.color,
    this.delay = defaultDelay,
  });

  static const defaultDelay = Duration(milliseconds: 300);

  final double size;
  final Color? color;
  final Duration delay;

  @override
  State<RucDelayedSpinner> createState() => _RucDelayedSpinnerState();
}

class _RucDelayedSpinnerState extends State<RucDelayedSpinner> {
  bool _shown = false;
  late final Timer _timer =
      Timer(widget.delay, () => setState(() => _shown = true));

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: widget.size,
        child: AnimatedOpacity(
          opacity: _shown ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          // 没显示出来之前不转：省掉每帧重画一个看不见的转圈。
          child: _shown
              ? CircularProgressIndicator(
                  strokeWidth: 2,
                  color: widget.color ??
                      Theme.of(context).extension<RucColors>()?.textSecondary,
                )
              : null,
        ),
      );
}

/// 一个数：还没有时不画，第一次有了淡入，之后数值变了从旧值滚到新值。
///
/// 规范要求「数值变化时数字滚动过去，而不是闪一下换掉」：积分从 12 变成 15，依次
/// 经过 13、14，看得出是涨了、涨了多少。数字属于内容，时长与曲线取元素变化那一档。
/// 滚到一半数值又变了，从此刻显示的数接着滚向新值，不跳回起点。
///
/// 第一次有数时直接显示终值、淡入，不从 0 滚上来：那等于说「刚刚涨了这么多」，是
/// 错的。减少动态效果时不滚，直接换成新值；有无之间的淡入淡出照旧（见 [RucSwitcher]）。
///
/// 只管整数：带小数的金额滚动时位数忽多忽少，另当别论。
class RucRollingNumber extends StatelessWidget {
  const RucRollingNumber({
    super.key,
    required this.value,
    required this.style,
    this.unit,
    this.unitStyle,
  });

  final int? value;

  /// 数字的样式。数字类样式本身是等宽数字，滚动时宽度不抖。
  final TextStyle style;

  /// 跟在数字后面的单位，空一格。
  final String? unit;
  final TextStyle? unitStyle;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    return RucSwitcher(
      alignment: AlignmentDirectional.topStart.resolve(Directionality.of(context)),
      child: value == null
          ? const SizedBox.shrink(key: ValueKey(false))
          : TweenAnimationBuilder<double>(
              key: const ValueKey(true),
              // 不给起点：第一次建出来就停在终值上。之后每次换终值，从当前显示的数起步。
              tween: Tween(end: value.toDouble()),
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              builder: (context, shown, _) => Text.rich(TextSpan(children: [
                TextSpan(text: '${shown.round()}', style: style),
                if (unit case final String unit) TextSpan(text: ' $unit', style: unitStyle),
              ])),
            ),
    );
  }
}

/// 网络图片：取到以后淡入，不是一下子冒出来。全应用的网络图片都用它。
///
/// 图片是内容，进来取元素进出那一档。已经在缓存里、同一帧就画得出来的
/// （`wasSynchronouslyLoaded`）直接显示：每次滚回来都淡一遍，看着像在重新加载。
/// 减少动态效果时照样淡入：淡入不是位移，而硬切会闪一下（与 [RucSwitcher] 同理）。
///
/// [placeholder] 垫在图片底下、撑满图片那一块，取到之前看到的是它；图片淡入时从
/// 上面盖住它。取不到时显示 [errorBuilder] 给的，不经过淡入。参数照 [Image.network]：
/// [cacheWidth] 的缓存键与直接用 `ResizeImage(DiskNetworkImage(...))` 的一致。
///
/// 图片存在手机上，十四天内不重下。同一网址的内容随时会变时把 [keep] 关掉。
class RucNetworkImage extends StatelessWidget {
  const RucNetworkImage(
    this.url, {
    super.key,
    this.width,
    this.height,
    this.fit,
    this.cacheWidth,
    this.placeholder,
    this.errorBuilder,
    this.keep = true,
  });

  final Uri url;
  final bool keep;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final int? cacheWidth;
  final Widget? placeholder;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) => Image(
        image: ResizeImage.resizeIfNeeded(
          cacheWidth,
          null,
          keep ? DiskNetworkImage(url) : NetworkImage(url.toString()) as ImageProvider,
        ),
        width: width,
        height: height,
        fit: fit,
        errorBuilder: errorBuilder,
        frameBuilder: (context, child, frame, synchronous) {
          if (synchronous) return child;
          // 图片本身一直留在树里，只改透明度：还没取到时它照样按 width、height
          // 占位，换成别的东西会让四周的排版在取到的那一刻动一下。
          final faded = AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: Motion.enter,
            curve: Motion.enterCurve,
            child: child,
          );
          final placeholder = this.placeholder;
          if (placeholder == null) return faded;
          return Stack(
            alignment: Alignment.center,
            children: [Positioned.fill(child: placeholder), faded],
          );
        },
      );
}

/// 提示条。全应用的提示条都从这里弹，内容只有一句话。
///
/// 提示条是元素的进出：进来取 [Motion.enter]，收走取 [Motion.exit]。Material 的默认值
/// 是进出各 250 毫秒；它只开放时长，长高与淡入的曲线是 [SnackBar] 内部定死的，这里
/// 不另造一个提示条去换曲线。提示条会长高、移动，减少动态效果时直接出现、直接消失。
///
/// 写在 [ScaffoldMessengerState] 上：不少调用处要在 await 之前先拿住它。[replace] 为真
/// 时先收走正在显示的那条，新的不必排队等旧的到时。
extension RucSnackBars on ScaffoldMessengerState {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showRucSnackBar(
    String message, {
    bool replace = false,
    SnackBarAction? action,
  }) {
    if (replace) hideCurrentSnackBar();
    return showRucSnackBarOf(Text(message), action: action);
  }

  /// 内容不止一句话的提示条（如带进度条的下载），进出与 [showRucSnackBar] 同一套。
  /// [duration] 给要等事情做完、由调用方自己收走的那种。
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showRucSnackBarOf(
    Widget content, {
    SnackBarAction? action,
    Duration? duration,
  }) {
    return showSnackBar(
      _RucSnackBar(
        content: content,
        action: action,
        duration: duration ?? const Duration(milliseconds: 4000),
      ),
      snackBarAnimationStyle: Motion.reduced(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(duration: Motion.enter, reverseDuration: Motion.exit),
    );
  }
}

/// 页面底部固定的那一块（[RucPage.bottomBar]）在哪：提示条要停在它上面，不盖住主按钮。
///
/// 底部那块画在 Scaffold 的 body 里，Scaffold 不知道有它；提示条由最外层的 Scaffold 摆，
/// 所以按 Scaffold 记着。
final snackFloors = Expando<GlobalKey>();

/// 停在页面底部那一块上方的提示条。同一条会同时挂在几个页面的 Scaffold 里（转场时前后
/// 两页都在），各页让开各自的，所以在它自己的 build 里量，不在弹出时定死。
class _RucSnackBar extends SnackBar {
  const _RucSnackBar({super.key, required super.content, super.action, super.duration, super.animation})
      // 带按钮的默认一直不收。
      : super(persist: false);

  @override
  SnackBar withAnimation(Animation<double> newAnimation, {Key? fallbackKey}) => _RucSnackBar(
        key: key ?? fallbackKey,
        content: content,
        action: action,
        duration: duration,
        animation: newAnimation,
      );

  @override
  State<SnackBar> createState() => _RucSnackBarState();
}

class _RucSnackBarState extends State<SnackBar> {
  /// Material 3 浮动提示条四周的默认留白。
  static const _inset = EdgeInsets.fromLTRB(15, 5, 15, 10);

  @override
  Widget build(BuildContext context) {
    final scaffold = Scaffold.maybeOf(context);
    final floor = (scaffold == null ? null : snackFloors[scaffold])?.currentContext?.findRenderObject();
    var lift = 0.0;
    if (floor is RenderBox) {
      if (floor.hasSize) {
        // 那一块自己垫了手势条，提示条也垫了一份，减去重复的。
        lift = math.max(0, floor.size.height - MediaQuery.viewPaddingOf(context).bottom);
      } else {
        // 页面和提示条同一帧出现，还没量出来。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
    }
    final snack = SnackBar(
      content: widget.content,
      action: widget.action,
      duration: widget.duration,
      persist: false,
      animation: widget.animation,
    );
    if (lift == 0) return snack;
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        snackBarTheme: theme.snackBarTheme.copyWith(insetPadding: _inset.copyWith(bottom: lift + Gap.s)),
      ),
      child: snack,
    );
  }
}

/// 按下时整块轻微缩放（小圆钮默认 `0.92`，大按钮／卡片可传 `0.97`），松开或拖离
/// 时回到原大，按即时反馈那一档。
///
/// 只听指针按下、移动与抬起，不参与手势竞争：里面的按钮照常收点击。指针移动超过
/// 触控阈值时自动撤回缩放，避免滑动列表经过按钮时误缩。按 Apple HIG，常规按压
/// 不自动触发触感；确需按下触感时显式传 `haptic: true`。减少动态效果时不缩放。
class RucPressScale extends StatefulWidget {
  const RucPressScale({
    super.key,
    required this.child,
    this.enabled = true,
    this.scale = 0.92,
    this.haptic = false,
  });

  final Widget child;
  final bool enabled;
  final double scale;
  final bool haptic;

  @override
  State<RucPressScale> createState() => _RucPressScaleState();
}

class _RucPressScaleState extends State<RucPressScale> {
  bool _down = false;
  Offset? _origin;

  void _set(bool down) {
    if (down == _down) return;
    setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: widget.enabled
            ? (e) {
                _origin = e.position;
                if (widget.haptic) HapticFeedback.selectionClick();
                _set(true);
              }
            : null,
        onPointerMove: widget.enabled
            ? (e) {
                if (_down &&
                    _origin != null &&
                    (e.position - _origin!).distance > 18) {
                  _set(false);
                }
              }
            : null,
        onPointerUp: (_) {
          _origin = null;
          _set(false);
        },
        onPointerCancel: (_) {
          _origin = null;
          _set(false);
        },
        child: AnimatedScale(
          scale: _down && widget.enabled && !Motion.reduced(context)
              ? widget.scale
              : 1,
          duration: Motion.press,
          curve: Motion.pressCurve,
          child: widget.child,
        ),
      );
}

/// 进行中的一行字：底色是 [base]，一道 [highlight] 的光从左往右扫过，一遍
/// [Motion.shimmer]，循环到它被换掉为止。说的是「这件事正在做」，代替转圈。
///
/// 减少动态效果时不扫，整行停在 [base]。
class RucShimmerText extends StatefulWidget {
  const RucShimmerText(
    this.text, {
    super.key,
    required this.style,
    required this.base,
    required this.highlight,
    this.maxLines = 1,
  });

  /// 最多几行，为 null 时不限。
  final int? maxLines;
  final String text;
  final TextStyle style;
  final Color base;
  final Color highlight;

  @override
  State<RucShimmerText> createState() => _RucShimmerTextState();
}

class _RucShimmerTextState extends State<RucShimmerText>
    with SingleTickerProviderStateMixin {
  late final _controller =
      AnimationController(vsync: this, duration: Motion.shimmer);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Text(
      widget.text,
      style: widget.style.copyWith(color: widget.base),
      maxLines: widget.maxLines,
      overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
    );
    if (Motion.reduced(context)) return text;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        // 光带宽约四成，从整行左外侧走到右外侧：两头都有一段完全是底色的时候，看得
        // 出是一遍一遍扫过去的，不是一直亮着。
        final v = rtl ? 1 - _controller.value : _controller.value;
        final x = -0.6 + 2.2 * v;
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: [widget.base, widget.highlight, widget.base],
            stops: [
              (x - 0.2).clamp(0.0, 1.0),
              x.clamp(0.0, 1.0),
              (x + 0.2).clamp(0.0, 1.0),
            ],
          ).createShader(bounds),
          child: child,
        );
      },
      child: text,
    );
  }
}
