import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
class CardRail extends StatefulWidget {
  const CardRail({
    super.key,
    required this.balance,
    required this.power,
    required this.face,
    required this.active,
  });

  /// 余额那张（正面）。
  final Widget balance;

  /// 宿舍电量那张。
  final Widget power;

  /// 官方卡面（背面）。账户还没取到时是 null，这时不能翻。
  final Widget? face;

  /// 校园卡标签页当前是否在前台。变成 false 时翻回正面。
  final bool active;

  @override
  State<CardRail> createState() => _CardRailState();
}

class _CardRailState extends State<CardRail>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _pages = PageController(viewportFraction: _fraction);
  late final _flip = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );

  /// 横滑一页占屏宽的比例：右边露出一截下一张，告诉人还能滑。
  static const _fraction = 0.8;

  /// 两张卡之间各让出的一半间距。
  static const _halfGap = 6.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flip.dispose();
    _pages.dispose();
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
    if (!widget.active || widget.face == null) _flip.value = 0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _flip.value = 0;
    }
  }

  void _toggle() {
    if (widget.face == null) return;
    HapticFeedback.selectionClick();
    if (_flip.value > 0 && _flip.status != AnimationStatus.reverse) {
      _flip.reverse();
      return;
    }
    // 只有余额那张在眼前时才能点到它；万一停在两页之间，先对齐。
    if (_pages.hasClients && _pages.page != 0) _pages.jumpToPage(0);
    _flip.forward();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final restWidth = width * _fraction - pageInset - _halfGap;
      final restHeight = restWidth / cardFaceAspect;
      final openWidth = width - 2 * pageInset;
      final openHeight = openWidth / cardFaceAspect;

      return AnimatedBuilder(
        animation: _flip,
        builder: (context, _) {
          final t = Curves.easeInOutCubic.transform(_flip.value);
          final flipping = _flip.value > 0;
          final height = _lerp(restHeight, openHeight, t);

          return Column(
            children: [
              SizedBox(
                height: height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // 横滑的那一排。翻面时整排向右让开，电量被推出屏幕。
                    Transform.translate(
                      offset: Offset((openWidth - restWidth + 40) * t, 0),
                      child: SizedBox(
                        height: restHeight,
                        child: PageView(
                          controller: _pages,
                          padEnds: false,
                          physics: flipping
                              ? const NeverScrollableScrollPhysics()
                              : null,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(
                                  left: pageInset, right: _halfGap),
                              // 翻面时由上面那张接手；这一张让出位置，不跟着画。
                              child: Visibility.maintain(
                                visible: !flipping,
                                child: Semantics(
                                  button: widget.face != null,
                                  label: widget.face == null
                                      ? null
                                      : l10n.cardFaceFlipToFront,
                                  child: GestureDetector(
                                    onTap: _toggle,
                                    child: widget.balance,
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: _halfGap),
                              child: widget.power,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (flipping)
                      Positioned(
                        left: pageInset,
                        top: 0,
                        width: _lerp(restWidth, openWidth, t),
                        height: height,
                        child: Semantics(
                          button: true,
                          label: l10n.cardFaceFlipBack,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _toggle,
                            child: _FlippingCard(
                              t: t,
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
                child: _Dots(controller: _pages, count: 2, color: c),
              ),
            ],
          );
        },
      );
    });
  }
}

double _lerp(double a, double b, double t) => a + (b - a) * t;

/// 翻转中的那张卡。[t] 从 0（正面朝上、原大）到 1（背面朝上、满宽）。
class _FlippingCard extends StatelessWidget {
  const _FlippingCard({
    required this.t,
    required this.reduceMotion,
    required this.frontWidth,
    required this.front,
    required this.back,
  });

  final double t;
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
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.card),
                  boxShadow: [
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

  final PageController controller;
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
          final page = controller.hasClients ? (controller.page ?? 0) : 0;
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < count; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: page.round() == i ? 18 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: page.round() == i
                        ? c.textPrimary
                        : c.textTertiary.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
