import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/brand_mark.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/onboarding.dart';
import '../async_view.dart';
import 'opening.dart';

/// 第一次打开、还没登录时的第一屏。
///
/// 设计规范里唯一允许整屏品牌色渐变、标语与装饰性主视觉的一页，理由见
/// docs/design.md「欢迎页」。主视觉是一组应用里真实的磁贴斜铺成的产品图，示例数据
/// 写死在这里。深浅色主题下长得一样。
///
/// 尺寸按 390×812 的画布给出、按屏宽等比换算；底部的字与按钮不随屏宽缩放。
///
/// [opening] 时从与系统启动画面重合的第一帧开始播开场（见 [Opening]），否则直接是
/// 终态。
class WelcomePage extends ConsumerStatefulWidget {
  const WelcomePage({super.key, this.opening = false}) : _preview = false;

  /// 从「调试」里再看一次开场：盖在当前页上整页重播。只是看，两个按钮都只是关掉
  /// 这一页，不登录、不记成看过欢迎页或播过开场。
  static Route<void> replay() => PageRouteBuilder<void>(
        // 直接盖上，与冷启动时一样从启动画面那一帧开始。
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const WelcomePage._preview(),
      );

  const WelcomePage._preview()
      : opening = true,
        _preview = true;

  final bool opening;
  final bool _preview;

  @override
  ConsumerState<WelcomePage> createState() => _WelcomePageState();
}

/// 画布宽度。主视觉的一切尺寸按它给，再乘屏宽与它的比。
const _canvasWidth = 390.0;

/// 渐变的三个色标，与主视觉下沿的渐隐同一个收尾色。
const _redLight = Color(0xFFA8262F);
const _red = Color(0xFF8C1D24);
const _redDeep = Color(0xFF5E1217);

/// 按钮下面那行字的颜色：白色 85%。
const _browseColor = Color(0xD9FFFFFF);

final _lightTheme = rucTheme(Brightness.light);

class _WelcomePageState extends ConsumerState<WelcomePage> with TickerProviderStateMixin {
  /// 开场的唯一时间轴。不播开场时一开始就在终点。
  ///
  /// 时长照给定的走：默认的控制器在系统要求减少动态效果时会把时长压到 5%，那一次
  /// 300 毫秒的淡入就成了一闪。
  late final _opening = AnimationController(
    vsync: this,
    duration: Opening.total,
    value: widget.opening ? 0 : 1,
    animationBehavior: AnimationBehavior.preserve,
  );

  /// 磁贴的慢浮动，开场里磁贴落定以后才开始。
  late final _float = AnimationController(vsync: this, duration: _floatPeriod);

  /// 系统要求减少动态效果。
  bool _reduced = false;

  /// 开场照「减少动态效果」播：各部分直接在终态，整页一次淡入。
  bool _reducedRun = false;

  /// 开场播完或被跳过。之前按钮不接点击，点屏幕任意处跳到终态。
  late bool _done = !widget.opening;

  bool _signingIn = false;

  @override
  void initState() {
    super.initState();
    _opening
      ..addListener(_maybeFloat)
      ..addStatusListener((status) {
        if (status.isCompleted && !_done) setState(() => _done = true);
      });
    if (widget.opening) {
      // 第一帧画完再起步：冷启动的第一帧常常要等，从 initState 就开始计时，开头那段
      // 停顿会被吃掉。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _opening.forward();
        if (!widget._preview) ref.read(welcomeProvider.notifier).markOpeningPlayed();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    if (widget.opening && !_opening.isAnimating && _opening.value == 0 && _reduced) {
      _reducedRun = true;
      _opening.duration = Opening.reducedFade;
    }
    // 减少动态效果时静止。
    if (_reduced) {
      _float.stop();
    } else {
      _maybeFloat();
    }
  }

  @override
  void dispose() {
    _opening.dispose();
    _float.dispose();
    super.dispose();
  }

  /// 开场此刻的样子。
  OpeningFrame get _frame => _reducedRun
      ? OpeningFrame.end
      : OpeningFrame.at(_opening.value * Opening.total.inMilliseconds);

  /// 磁贴落定以后开始浮动；跳过时立即开始。浮动从 0 起，与落定的位置接上。
  void _maybeFloat() {
    if (_float.isAnimating || _reduced) return;
    if (_opening.isCompleted || _frame.floating) _float.repeat();
  }

  void _skip() => _opening.value = 1;

  void _close() => Navigator.of(context).pop();

  Future<void> _signIn() async {
    setState(() => _signingIn = true);
    final done = await signIn(context, ref, portalSystem);
    if (!mounted) return;
    setState(() => _signingIn = false);
    if (done) await ref.read(welcomeProvider.notifier).dismiss();
  }

  /// 随开场显现：[progress] 从 0 到 1，淡入并从下方 [rise] 处上移到位。
  Widget _reveal(double Function(OpeningFrame) progress, double rise, Widget child) =>
      AnimatedBuilder(
        animation: _opening,
        builder: (context, child) {
          final t = progress(_frame);
          return Opacity(
            opacity: t,
            child: rise == 0
                ? child
                : Transform.translate(offset: Offset(0, (1 - t) * rise), child: child),
          );
        },
        child: child,
      );

  /// 减少动态效果时的开场：整页一次淡入。
  Widget _pageFade(Widget child) => AnimatedBuilder(
    animation: _opening,
    builder: (context, child) => Opacity(
      opacity: _reducedRun ? Opening.enterCurve.transform(_opening.value) : 1,
      child: child,
    ),
    child: child,
  );

  /// 标语：一个字一个字地上升、淡入。读屏读整句。
  Widget _title(String text) {
    const style = TextStyle(
      color: Colors.white,
      fontSize: 44,
      fontWeight: FontWeight.w700,
      height: 1.1,
      letterSpacing: 44 * -0.02,
    );
    return Semantics(
      label: text,
      header: true,
      child: ExcludeSemantics(
        child: Text.rich(
          TextSpan(
            children: [
              for (final (i, char) in text.characters.indexed)
                WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: _reveal((f) => f.titleChar(i), 22, Text(char, style: style)),
                ),
            ],
          ),
          style: style,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    final Size(:width, :height) = media.size;
    // 手机竖屏按屏宽换算；竖着的平板还要看高度，不然主视觉一直铺到文案底下。横屏时主视觉
    // 在右半边，文案在左半边。
    final side = width > height;
    final s = side
        ? math.min(width / 2 / (_canvasWidth + 60), height / 600)
        : width < 600
            ? width / _canvasWidth
            : math.min(width / _canvasWidth, height / 844);
    final left = side ? width * 0.75 - _canvasWidth * s / 2 : (width - _canvasWidth * s) / 2;
    // 启动的头一帧屏幕大小可能还是 0。
    final text = math.max(0.0, math.min((side ? width / 2 - media.padding.left : width) - 48, 480.0));
    final top = side ? (height - 560 * s) / 2 : 0.0;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      // 整页按浅色主题取令牌：按钮是白底正文色的字，深色主题下也一样。
      child: Theme(
        data: _lightTheme,
        child: Scaffold(
          // 与系统启动画面同一个底色：开场第一帧只有它和正中的标志。
          backgroundColor: _red,
          body: _pageFade(
            Stack(
              children: [
                Positioned.fill(
                  child: _reveal(
                    (f) => f.backdrop,
                    0,
                    const RepaintBoundary(child: CustomPaint(painter: _Backdrop())),
                  ),
                ),
                Positioned(
                  left: left,
                  top: top,
                  width: width,
                  height: math.max(height, 600),
                  child: _Hero(scale: s, opening: _opening, float: _float, frame: () => _frame),
                ),
                if (!side)
                  Positioned.fill(
                  child: _reveal(
                    (f) => f.shade,
                    0,
                    Stack(
                      children: [
                        // 渐隐以下一直到屏幕底都是收尾色：底色的径向渐变在这一段还没到
                        // 收尾色，不铺这一块，渐隐的下沿会留一道浅色的接缝。
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 620 * s,
                          bottom: 0,
                          child: const ColoredBox(color: _redDeep),
                        ),
                        // 主视觉下沿融进底色。
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 360 * s,
                          height: 260 * s,
                          child: const IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Color(0x005E1217), _redDeep],
                                  stops: [0, 0.7],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: side ? 24 + media.padding.left : (width - text) / 2,
                  width: text,
                  bottom: media.padding.bottom + (side ? Gap.l : 34),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: AnimatedBuilder(
                          animation: _opening,
                          builder: (context, child) {
                            final f = _frame;
                            return _FlyingMark(
                              from: media.size.center(Offset.zero),
                              travel: f.markTravel,
                              diameter: f.markDiameter,
                              child: child!,
                            );
                          },
                          child: const ExcludeSemantics(
                            child: BrandMark(diameter: Opening.markDiameter),
                          ),
                        ),
                      ),
                      const SizedBox(height: Opening.markGap),
                      _title(l10n.welcomeTitle),
                      const SizedBox(height: 10),
                      _reveal(
                        (f) => f.subtitle,
                        10,
                        Text(
                          l10n.welcomeSubtitle,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.72),
                            fontSize: 16,
                            height: 1.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 26),
                      IgnorePointer(
                        ignoring: !_done,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _reveal(
                              (f) => f.signIn,
                              16,
                              RucButton(
                                label: l10n.welcomeSignIn,
                                busy: _signingIn,
                                onPressed: widget._preview ? _close : _signIn,
                              ),
                            ),
                            const SizedBox(height: Gap.xs),
                            _reveal(
                              (f) => f.browse,
                              0,
                              TextButton(
                                onPressed: _signingIn
                                    ? null
                                    : widget._preview
                                        ? _close
                                        : () => ref.read(welcomeProvider.notifier).dismiss(),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size.fromHeight(48),
                                  foregroundColor: _browseColor,
                                  shape: rucShape(Radii.control),
                                ),
                                child: Text(
                                  l10n.welcomeBrowse,
                                  style: context.type.button.copyWith(color: _browseColor),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // 开场中点屏幕任意处跳到终态。盖在最上面，这一下不会同时点到按钮。
                if (!_done)
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey('welcome-opening-skip'),
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (_) => _skip(),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 整屏的人大红径向渐变：椭圆，中心在 (70%, 20%)，横向半径 120% 屏宽、纵向 70% 屏高。
class _Backdrop extends CustomPainter {
  const _Backdrop();

  @override
  void paint(Canvas canvas, Size size) {
    final matrix = Matrix4.identity()
      ..translateByDouble(size.width * 0.7, size.height * 0.2, 0, 1)
      ..scaleByDouble(size.width * 1.2, size.height * 0.7, 1, 1);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          1,
          const [_redLight, _red, _redDeep],
          const [0, 0.45, 1],
          TileMode.clamp,
          matrix.storage,
        ),
    );
  }

  @override
  bool shouldRepaint(_Backdrop oldDelegate) => false;
}

/// 斜铺的一组磁贴。
///
/// 画布上：舞台左右各出屏 40、上 20、高 520，透视距离 1100，透视原点在舞台正中；
/// 400×600 的磁贴平面中心放在舞台的 (58%, 42%)，先 rotateX 50°、再 rotateZ −30°、
/// 放大 1.05。整组再按屏宽缩放。
///
/// 平面本身不动；开场里磁贴在平面里沿法线落下，之后慢浮动。
class _Hero extends StatelessWidget {
  const _Hero({
    required this.scale,
    required this.opening,
    required this.float,
    required this.frame,
  });

  final double scale;
  final Animation<double> opening;
  final Animation<double> float;
  final OpeningFrame Function() frame;

  static const _stageLeft = -40.0;
  static const _stageTop = 20.0;
  static const _stageWidth = _canvasWidth + 80;
  static const _stageHeight = 520.0;
  static const _perspective = 1100.0;
  static const _planeWidth = 400.0;
  static const _planeHeight = 600.0;

  Matrix4 get _matrix {
    const origin = Offset(_stageLeft + _stageWidth / 2, _stageTop + _stageHeight / 2);
    const center = Offset(_stageLeft + _stageWidth * 0.58, _stageTop + _stageHeight * 0.42);
    // 与 CSS 的 perspective 同一个矩阵：离观者越近（z 越大）越大。
    final perspective = Matrix4.identity()..setEntry(3, 2, -1 / _perspective);
    return Matrix4.diagonal3Values(scale, scale, 1)
      ..multiply(Matrix4.translationValues(origin.dx, origin.dy, 0))
      ..multiply(perspective)
      ..multiply(Matrix4.translationValues(center.dx - origin.dx, center.dy - origin.dy, 0))
      ..multiply(Matrix4.rotationX(50 * math.pi / 180))
      ..multiply(Matrix4.rotationZ(-30 * math.pi / 180))
      // 与 CSS 的 scale(1.05) 一样只放大平面，不放大法线方向：磁贴离平面的高度照给定的值。
      ..multiply(Matrix4.diagonal3Values(1.05, 1.05, 1))
      ..multiply(Matrix4.translationValues(-_planeWidth / 2, -_planeHeight / 2, 0));
  }

  @override
  Widget build(BuildContext context) {
    // 装饰：读屏跳过，也不接手势。
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: Transform(
            transform: _matrix,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: _planeWidth,
                height: _planeHeight,
                child: _Plane(opening: opening, float: float, frame: frame),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 磁贴平面：两列网格，第一张横跨两列，整组在平面里上下居中。
class _Plane extends StatelessWidget {
  const _Plane({required this.opening, required this.float, required this.frame});

  final Animation<double> opening;
  final Animation<double> float;
  final OpeningFrame Function() frame;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    const course = CoursePalette.light;
    // 课程、成绩取课表色板里对应的那两档，电量取电量令牌，都按浅色主题。
    final courseTint = course[14];
    final gradeTint = course[9];
    const colors = RucColors.light;

    // 六张按顺序：课程、校园卡、电量、研讨室、成绩、周次。
    final motion = Listenable.merge([opening, float]);
    Widget card(int index, _Sample sample) => _Floating(
      motion: motion,
      float: float,
      drop: () => frame().card(index),
      child: _SampleCard(sample: sample),
    );

    const gap = 16.0;
    Widget row(Widget a, Widget? b) => IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: a),
              const SizedBox(width: gap),
              Expanded(child: b ?? const SizedBox()),
            ],
          ),
        );

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          card(
            0,
            _Sample(
              background: courseTint.surface,
              foreground: courseTint.text,
              lines: [
                _Line.meta(l10n.welcomeSampleNextClass),
                _Line.title(l10n.welcomeSampleCourse, size: 24),
                _Line.meta(l10n.welcomeSampleRoom),
              ],
            ),
          ),
          const SizedBox(height: gap),
          row(
            card(
              1,
              _Sample(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFFB3313A), Color(0xFF6E141A)],
                ),
                foreground: Colors.white,
                chip: true,
                lines: [
                  _Line.meta(l10n.welcomeSampleCard),
                  const _Line.figure('¥86.40'),
                ],
              ),
            ),
            card(
              2,
              _Sample(
                background: colors.electricity,
                foreground: colors.onElectricity,
                lines: [
                  _Line.meta(l10n.welcomeSamplePower),
                  const _Line.title('49 kWh'),
                ],
              ),
            ),
          ),
          const SizedBox(height: gap),
          row(
            card(
              3,
              _Sample(
                background: colors.surface,
                foreground: colors.textPrimary,
                lines: [
                  _Line.meta(l10n.welcomeSampleStudyRoom),
                  _Line.title(l10n.welcomeSampleLibrary),
                ],
              ),
            ),
            card(
              4,
              _Sample(
                background: gradeTint.surface,
                foreground: gradeTint.text,
                lines: [
                  _Line.meta(l10n.welcomeSampleGrade),
                  const _Line.title('A 4.0'),
                ],
              ),
            ),
          ),
          const SizedBox(height: gap),
          row(
            card(
              5,
              _Sample(
                background: colors.background,
                foreground: colors.textPrimary,
                lines: [
                  _Line.meta(l10n.welcomeSampleWeek),
                  _Line.title(l10n.welcomeSampleExams),
                ],
              ),
            ),
            null,
          ),
        ],
      ),
    );
  }
}

/// 每张磁贴在 Z 方向浮动的幅度与周期。
const _floatHeight = 18.0;
const _floatPeriod = Duration(seconds: 7);

/// 一张磁贴离平面的高度：开场里从上方落下，之后六张同步在 0 到 [_floatHeight] 之间
/// 缓入缓出地往复。
class _Floating extends StatelessWidget {
  const _Floating({
    required this.motion,
    required this.float,
    required this.drop,
    required this.child,
  });

  /// 开场与浮动，哪个动都要重算。
  final Listenable motion;
  final Animation<double> float;
  final CardDrop Function() drop;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: motion,
    builder: (context, child) {
      final d = drop();
      final z = d.z + _floatHeight * (1 - math.cos(2 * math.pi * float.value)) / 2;
      return Opacity(
        opacity: d.opacity,
        child: Transform(
          transform: Matrix4.translationValues(0, 0, z),
          child: Stack(
            // 约束原样交给磁贴：网格里同一行的两张要被撑到一样高。
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: ShapeDecoration(shape: rucShape(22), shadows: [d.shadow]),
                ),
              ),
              child!,
            ],
          ),
        ),
      );
    },
    // 内容本身不变：每帧只换外面的变换与阴影，不重画字。
    child: RepaintBoundary(child: child),
  );
}

enum _LineKind { meta, title, figure }

class _Line {
  const _Line.meta(this.text)
      : kind = _LineKind.meta,
        size = 13;
  const _Line.title(this.text, {this.size = 20}) : kind = _LineKind.title;
  const _Line.figure(this.text)
      : kind = _LineKind.figure,
        size = 34;

  final String text;
  final _LineKind kind;
  final double size;
}

class _Sample {
  const _Sample({
    this.background,
    this.gradient,
    required this.foreground,
    required this.lines,
    this.chip = false,
  });

  final Color? background;
  final Gradient? gradient;
  final Color foreground;
  final List<_Line> lines;

  /// 右上角的金色芯片（校园卡）。
  final bool chip;
}

class _SampleCard extends StatelessWidget {
  const _SampleCard({required this.sample});

  final _Sample sample;

  @override
  Widget build(BuildContext context) {
    final fg = sample.foreground;
    TextStyle style(_Line line) => switch (line.kind) {
          _LineKind.meta =>
            TextStyle(fontSize: line.size, height: 1.3, color: fg.withValues(alpha: 0.72)),
          _LineKind.title => TextStyle(
              fontSize: line.size, fontWeight: FontWeight.w700, height: 1.25, color: fg),
          _LineKind.figure => context.type.figureL.copyWith(fontSize: line.size, color: fg),
        };
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: sample.background,
        gradient: sample.gradient,
        shape: rucShape(22),
      ),
      // 内容贴底：横跨两列的那张由内容撑高（至少 118），同一行的两张一样高。
      child: Stack(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 118),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, line) in sample.lines.indexed) ...[
                      if (i > 0) const SizedBox(height: 2),
                      Text(line.text, style: style(line)),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (sample.chip)
            const Positioned(
              top: 16,
              right: 16,
              child: SizedBox(
                width: 30,
                height: 22,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.all(Radius.circular(Radii.mark + 1))),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFFF3D9A0), Color(0xFFC9A65C)],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 标志：终态在槽位里，开场里从屏幕正中 [from]（全局坐标）沿 [travel] 的比例走向
/// 槽位，直径是 [diameter]。
///
/// 槽位的位置要等排版完才知道，所以在绘制时才算：第一帧 [travel] 为零，与排版结果无关，
/// 标志一定在屏幕正中，与系统启动画面重合。
class _FlyingMark extends SingleChildRenderObjectWidget {
  const _FlyingMark({
    required this.from,
    required this.travel,
    required this.diameter,
    required super.child,
  });

  final Offset from;
  final Offset travel;
  final double diameter;

  @override
  _RenderFlyingMark createRenderObject(BuildContext context) =>
      _RenderFlyingMark(from, travel, diameter);

  @override
  void updateRenderObject(BuildContext context, _RenderFlyingMark renderObject) {
    renderObject
      ..from = from
      ..travel = travel
      ..diameter = diameter;
  }
}

class _RenderFlyingMark extends RenderProxyBox {
  _RenderFlyingMark(this._from, this._travel, this._diameter);

  Offset _from;
  set from(Offset value) {
    if (value == _from) return;
    _from = value;
    markNeedsPaint();
  }

  Offset _travel;
  set travel(Offset value) {
    if (value == _travel) return;
    _travel = value;
    markNeedsPaint();
  }

  double _diameter;
  set diameter(double value) {
    if (value == _diameter) return;
    _diameter = value;
    markNeedsPaint();
  }

  /// 从槽位到此刻标志所在的变换。
  Matrix4 get _transform {
    final center = size.center(Offset.zero);
    final slot = localToGlobal(center);
    // 此刻标志中心离槽位中心的距离：从正中出发，已走过 travel 的比例。
    final shift = Offset(
      (_from.dx - slot.dx) * (1 - _travel.dx),
      (_from.dy - slot.dy) * (1 - _travel.dy),
    );
    final scale = _diameter / size.width;
    return Matrix4.translationValues(center.dx + shift.dx, center.dy + shift.dy, 0)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      context.pushTransform(needsCompositing, offset, _transform, super.paint);

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.multiply(_transform);
}
