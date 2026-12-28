import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/motion.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'card_face.dart';

/// 校园卡页顶部那一排：余额与宿舍电量两张横滑，余额那张点一下翻到官方卡面。
///
/// **翻面是原地的。**卡片不离开这一排、不移到屏幕中间：它一边翻、一边等比长到
/// 内容区满宽（官方卡面在网页上就是这么宽），右边的电量被推出屏幕，下面的内容被
/// 推下去。正面与官方卡面同一个宽高比，所以放大只是等比缩放，翻转中途不变形。
///
/// 立体感只在转动时出现：卡片朝人抬起、侧过去时露出厚度、表面扫过一道光、背光
/// 那面变暗、下方投影随抬起变大变虚。静止时两面都是平的，与其余界面一致。系统开
/// 了「减少动态效果」时不转，改为淡入淡出。
///
/// 卡面上是姓名、照片、学号，不该一直亮着：离开这个标签页、App 退到后台时自动翻
/// 回余额。
///
/// 开了「出示卡面」验证时，翻之前先过系统验证：卡片先轻轻按下、再抬起一点，等
/// 验证；通过就从抬起的样子接着翻过去，动作是连着的；取消则落回原处、左右轻晃一
/// 下，什么都不说——取消是人自己的选择。
class CardRail extends StatefulWidget {
  const CardRail({
    super.key,
    required this.balance,
    required this.power,
    required this.face,
    required this.active,
    this.willVerify,
    this.verify,
    this.balanceKey,
    this.lifted,
  });

  /// 这一排在 [width] 宽时，一张卡平放的大小。从别处打开扫一扫时，被拿起的卡也
  /// 是这么大。
  static Size restSize(double width) {
    final w = width * _CardRailState._fraction - pageInset - _CardRailState._halfGap;
    return Size(w, w / cardFaceAspect);
  }

  /// 余额那张所在的格子。扫码付款时量它的位置，卡从这里被拿起、落回这里。
  final GlobalKey? balanceKey;

  /// 余额那张被扫码付款拿起来了。为真时这一格空着（卡在上层），并且这一排回到
  /// 余额那张、卡面翻回正面：卡要从它平时的位置起飞。
  final ValueListenable<bool>? lifted;

  /// 余额那张（正面）。
  final Widget balance;

  /// 宿舍电量那张。
  final Widget power;

  /// 官方卡面（背面）。账户还没取到时是 null，这时不能翻。
  final Widget? face;

  /// 校园卡标签页当前是否在前台。变成 false 时翻回正面。
  final bool active;

  /// 这次翻面要不要先验证。为真才做「按下、抬起、等待」那一段。
  final bool Function()? willVerify;

  /// 弹系统验证，返回通过与否。
  final Future<bool> Function()? verify;

  @override
  State<CardRail> createState() => _CardRailState();
}

class _CardRailState extends State<CardRail>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _rail = ScrollController();
  late final _flip = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );

  /// 等验证时的「按下、抬起」：0 平放，0.5 按到底，1 抬起并停在那里等。
  late final _prep = AnimationController(vsync: this, duration: Motion.enter);

  /// 抬起的那点高度正在收回。收回时直接落下，不倒着再经过一遍「按到底」。
  bool _settling = false;

  /// 验证没过时的轻晃。
  late final _shake = AnimationController(vsync: this, duration: Motion.page);

  /// 正在等验证。这期间再点不理。
  bool _verifying = false;

  /// 一张卡占屏宽的比例（含页边距与半个间距）：右边露出一截下一张，告诉人还能滑。
  static const _fraction = 0.8;

  /// 两张卡之间各让出的一半间距。
  static const _halfGap = 6.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.lifted?.addListener(_onLifted);
  }

  void _onLifted() {
    if (widget.lifted?.value ?? false) {
      _flip.value = 0;
      if (_rail.hasClients) _rail.jumpTo(0);
    }
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.lifted?.removeListener(_onLifted);
    _flip.dispose();
    _prep.dispose();
    _shake.dispose();
    _rail.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 卡面的底图要先解码好：第一次翻面时才去读，翻过来的那一下底图是空的。
    for (final asset in OfficialCardFace.assets) {
      precacheImage(AssetImage(asset), context);
    }
  }

  @override
  void didUpdateWidget(CardRail old) {
    super.didUpdateWidget(old);
    if (old.lifted != widget.lifted) {
      old.lifted?.removeListener(_onLifted);
      widget.lifted?.addListener(_onLifted);
    }
    if (!widget.active || widget.face == null) _flip.value = 0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _flip.value = 0;
    }
  }

  Future<void> _toggle() async {
    if (widget.face == null || _verifying) return;
    unawaited(HapticFeedback.selectionClick());
    if (_flip.value > 0 && _flip.status != AnimationStatus.reverse) {
      _flip.reverse();
      return;
    }
    // 只有余额那张在眼前时才能点到它；万一停在两张之间，先对齐。
    if (_rail.hasClients && _rail.offset != 0) _rail.jumpTo(0);

    final verify = widget.verify;
    if (verify == null || !(widget.willVerify?.call() ?? false)) {
      _flip.forward();
      return;
    }

    _verifying = true;
    _settling = false;
    // 按下、抬起，与系统验证框一起出现；验证框的入场动画与这一段同时进行。
    final lifted = _prep.forward(from: 0);
    final ok = await verify();
    await lifted;
    _verifying = false;
    if (!mounted) return;
    _settling = true;
    if (ok) {
      // 接着翻：抬起的那点高度随翻面一起收回，不先落下再翻。
      _prep.animateBack(0, duration: _flip.duration, curve: _flipCurve);
      _flip.forward();
    } else {
      await _prep.animateBack(0, duration: Motion.exit, curve: Motion.exitCurve);
      if (mounted) _shake.forward(from: 0);
    }
  }

  /// 「按下、抬起」对应的缩放：先缩到 0.975，再抬到 1.03。抬起减速落定，不冲过
  /// 1.03 再弹回来：卡片停在那里等验证，晃一下像是出了什么事。
  static double _prepScale(double p) => p < 0.5
      ? 1 - 0.025 * Motion.pressCurve.transform(p / 0.5)
      : 0.975 + 0.055 * Motion.enterCurve.transform((p - 0.5) / 0.5);

  /// 翻面起、落都要慢：一张有分量的卡，中间转得最快。来回同一条曲线，翻到一半再点一下，
  /// 从那个角度往回转。
  static const _flipCurve = Curves.easeInOutCubic;

  /// 轻晃的横向位移：来回三下，越晃越小。
  static double _shakeOffset(double s) =>
      s == 0 ? 0 : math.sin(s * math.pi * 6) * 7 * (1 - s);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final reduceMotion = Motion.reduced(context);

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final rest = CardRail.restSize(width);
      final restWidth = rest.width;
      final restHeight = rest.height;
      final openWidth = width - 2 * pageInset;
      final openHeight = openWidth / cardFaceAspect;

      return AnimatedBuilder(
        animation: Listenable.merge([_flip, _prep, _shake]),
        builder: (context, _) {
          final t = _flipCurve.transform(_flip.value);
          // 减少动态效果时不按下、不抬起、不晃；大小在两面都看不见的那一刻换掉，不一路长过去。
          final grown = reduceMotion ? (t < 0.5 ? 0.0 : 1.0) : t;
          final prepScale = reduceMotion
              ? 1.0
              : _settling
                  ? 1 + 0.03 * _prep.value
                  : _prepScale(_prep.value);
          final shake = reduceMotion ? 0.0 : _shakeOffset(_shake.value);
          final flipping = _flip.value > 0;
          final height = _lerp(restHeight, openHeight, grown);

          return Column(
            children: [
              SizedBox(
                height: height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // 横滑的那一排。翻面时整排向右让开，电量被推出屏幕。
                    Transform.translate(
                      offset: Offset((openWidth - restWidth + 40) * grown, 0),
                      child: SizedBox(
                        height: restHeight,
                        // 不用 PageView：它按「一页 0.8 屏宽」吸附，两张时第二页的
                        // 起点在 0.8 屏宽处，内容却只能滚 0.6 屏宽，滑到底也到不
                        // 了第二页，电量卡右边只剩半个间距。这里只吸附两头：最左
                        // 是余额，最右是电量，右边留出与左边相同的页边距。
                        child: ListView(
                          controller: _rail,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: pageInset),
                          physics: flipping
                              ? const NeverScrollableScrollPhysics()
                              : const _EndSnapPhysics(),
                          children: [
                            SizedBox(
                              key: widget.balanceKey,
                              width: restWidth,
                              // 翻面时由上面那张接手；被扫码拿起时卡在上层。这两种
                              // 时候这一张让出位置，不跟着画。
                              child: Visibility.maintain(
                                visible: !flipping && !(widget.lifted?.value ?? false),
                                child: Semantics(
                                  button: widget.face != null,
                                  label: widget.face == null
                                      ? null
                                      : l10n.cardFaceFlipToFront,
                                  child: GestureDetector(
                                    onTap: _toggle,
                                    child: Transform(
                                      alignment: Alignment.center,
                                      transform: Matrix4.translationValues(
                                          shake, 0, 0)
                                        ..multiply(Matrix4.diagonal3Values(
                                            prepScale, prepScale, 1)),
                                      child: widget.balance,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 2 * _halfGap),
                            SizedBox(width: restWidth, child: widget.power),
                          ],
                        ),
                      ),
                    ),
                    if (flipping)
                      Positioned(
                        left: pageInset,
                        top: 0,
                        width: _lerp(restWidth, openWidth, grown),
                        height: height,
                        child: Semantics(
                          button: true,
                          label: l10n.cardFaceFlipBack,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _toggle,
                            child: _FlippingCard(
                              t: t,
                              liftScale: prepScale,
                              reduceMotion: reduceMotion,
                              frontWidth: restWidth,
                              front: SizedBox(
                                width: restWidth,
                                height: restHeight,
                                child: widget.balance,
                              ),
                              back: widget.face!,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Opacity(
                opacity: 1 - t,
                child: _Dots(controller: _rail, count: 2, color: c),
              ),
            ],
          );
        },
      );
    });
  }
}

double _lerp(double a, double b, double t) => a + (b - a) * t;

/// 只停在两头：松手时按甩的方向走到那一头；没甩就按过没过一半。
class _EndSnapPhysics extends ScrollPhysics {
  const _EndSnapPhysics({super.parent});

  @override
  _EndSnapPhysics applyTo(ScrollPhysics? ancestor) => _EndSnapPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (position.outOfRange) return super.createBallisticSimulation(position, velocity);
    final tolerance = toleranceFor(position);
    final min = position.minScrollExtent, max = position.maxScrollExtent;
    final target = velocity.abs() > minFlingVelocity
        ? (velocity > 0 ? max : min)
        : (position.pixels > (min + max) / 2 ? max : min);
    if ((target - position.pixels).abs() < tolerance.distance) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: tolerance);
  }
}

/// 翻转中的那张卡。[t] 从 0（正面朝上、原大）到 1（背面朝上、满宽）。
class _FlippingCard extends StatelessWidget {
  const _FlippingCard({
    required this.t,
    this.liftScale = 1,
    required this.reduceMotion,
    required this.frontWidth,
    required this.front,
    required this.back,
  });

  final double t;

  /// 验证前抬起的那点放大，翻面开始后随之收回。
  final double liftScale;

  final bool reduceMotion;

  /// 正面原大时的宽度。正面的圆角是在这个宽度上定的，放大后按比例跟着变。
  final double frontWidth;

  /// 按正面原大排好的余额卡，整体缩放，不随尺寸重排。
  final Widget front;

  final Widget back;

  @override
  Widget build(BuildContext context) {
    // 正面整张等比缩放：里面的字与数字不重排、不跑位，像一张硬卡片。
    final frontFace = FittedBox(child: front);

    if (reduceMotion) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Opacity(opacity: (1 - 2 * t).clamp(0, 1), child: frontFace),
          Opacity(opacity: (2 * t - 1).clamp(0, 1), child: back),
        ],
      );
    }

    final angle = math.pi * t;
    final lift = math.sin(angle); // 0 → 1 → 0，转到一半时最高
    final facing = math.cos(angle).abs(); // 正对人时为 1，侧过去为 0
    final showBack = angle > math.pi / 2;

    final transform = Matrix4.identity()
      ..setEntry(3, 2, 0.0009) // 透视
      ..multiply(Matrix4.diagonal3Values(liftScale, liftScale, 1))
      ..multiply(Matrix4.translationValues(0, 0, -50 * lift)) // 朝人抬起
      ..multiply(Matrix4.rotationX(-0.06 * lift)) // 抬起时略微前倾
      ..multiply(Matrix4.rotationY(angle));

    final face = Stack(
      fit: StackFit.expand,
      children: [
        // 卡的厚度：只在侧过去时看得见。夹在两面之间，面朝人时被盖住。
        for (final left in [true, false])
          Positioned(
            left: left ? -1.5 : null,
            right: left ? null : -1.5,
            top: Radii.card,
            bottom: Radii.card,
            width: 3,
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.rotationY(math.pi / 2),
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFFA8323B), Color(0xFF6E1219)],
                  ),
                ),
              ),
            ),
          ),
        // 背面要再转半圈，否则是镜像的。
        showBack
            ? Transform(
                alignment: Alignment.center,
                transform: Matrix4.rotationY(math.pi),
                child: _Lit(
                  sweep: 1 - t,
                  lift: lift,
                  facing: facing,
                  radius: 12 / cardFaceSize.width,
                  child: back,
                ),
              )
            : _Lit(
                sweep: t,
                lift: lift,
                facing: facing,
                radius: Radii.card / frontWidth,
                child: frontFace,
              ),
      ],
    );

    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        // 投影：落在页面上，不跟着卡转。抬得越高越大越虚，宽度随卡侧转收窄。
        Transform.translate(
          offset: Offset(0, 10 + 26 * lift),
          child: Transform.scale(
            scaleX: math.max(facing, 0.6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset, vertical: Gap.m),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: rucShape(Radii.card),
                  shadows: [
                    BoxShadow(
                      color: const Color(0xFF280A0C)
                          .withValues(alpha: 0.2 * lift),
                      blurRadius: 12 + 16 * lift,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Transform(
          alignment: Alignment.center,
          transform: transform,
          child: face,
        ),
      ],
    );
  }
}

/// 给一面加上转动时的光：一道扫过的反光，与转离光源时的变暗。
///
/// 只在转动时有：[lift] 为 0（静止）时两层都是透明的。
class _Lit extends StatelessWidget {
  const _Lit({
    required this.sweep,
    required this.lift,
    required this.facing,
    required this.radius,
    required this.child,
  });

  /// 反光扫到哪里，0 到 1。
  final double sweep;
  final double lift;
  final double facing;

  /// 这一面的圆角，按宽度的比例给（两面放大后都跟着缩放）。
  final double radius;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final r = BorderRadius.circular(radius * box.maxWidth);
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          IgnorePointer(
            child: ClipRSuperellipse(
              borderRadius: r,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Opacity(
                    opacity: lift,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment(-3 + 4 * sweep, -0.4),
                          end: Alignment(-1 + 4 * sweep, 0.4),
                          colors: const [
                            Color(0x00FFFFFF),
                            Color(0x38FFFFFF),
                            Color(0x00FFFFFF),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ColoredBox(
                    color: Colors.black.withValues(alpha: (1 - facing) * 0.35),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    });
  }
}

/// 横滑卡片下面的页码点，告诉人右边还有一张。
class _Dots extends StatelessWidget {
  const _Dots({required this.controller, required this.count, required this.color});

  final ScrollController controller;
  final int count;
  final RucColors color;

  @override
  Widget build(BuildContext context) {
    final c = color;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gap.m),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          // 按滑过的比例算到第几张：两头各是一张，中间按比例过渡。
          // 第一帧还没量出内容宽度，这时就是停在第一张。
          final max = controller.hasClients && controller.position.hasContentDimensions
              ? controller.position.maxScrollExtent
              : 0.0;
          final page = max > 0 ? controller.offset.clamp(0, max) / max * (count - 1) : 0.0;
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 跟着手指走：滑到一半，当前那颗缩回一半、下一颗长出一半，与「今天」
              // 叠放的小点同一种。先前按四舍五入的页码跳，过了一半才猛地一换。
              for (var i = 0; i < count; i++)
                Builder(builder: (context) {
                  final near = (1 - (page - i).abs()).clamp(0.0, 1.0).toDouble();
                  return Container(
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: 6 + 12 * near,
                    height: 6,
                    decoration: BoxDecoration(
                      color: Color.lerp(c.textTertiary.withValues(alpha: 0.4),
                          c.textPrimary, near),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  );
                }),
            ],
          );
        },
      ),
    );
  }
}
