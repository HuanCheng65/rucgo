import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/onboarding.dart';
import '../async_view.dart';

/// 第一次打开、还没登录时的第一屏。
///
/// 设计规范里唯一允许整屏品牌色渐变、标语与装饰性主视觉的一页，理由见
/// docs/design.md「欢迎页」。主视觉是一组应用里真实的磁贴斜铺成的产品图，示例数据
/// 写死在这里。深浅色主题下长得一样。
///
/// 尺寸按 390×812 的画布给出、按屏宽等比换算；底部的字与按钮不随屏宽缩放。
class WelcomePage extends ConsumerStatefulWidget {
  const WelcomePage({super.key});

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
  /// 进场：标语、副标题、按钮依次淡入上移。
  late final _enter = AnimationController(vsync: this, duration: _enterTotal)..forward();

  bool _signingIn = false;

  /// 三段各取 [Motion.enter]，前后错开 [_stagger]。
  static const _stagger = Duration(milliseconds: 80);
  static final _enterTotal = Motion.enter + _stagger * 2;

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    setState(() => _signingIn = true);
    final done = await signIn(context, ref, portalSystem);
    if (!mounted) return;
    setState(() => _signingIn = false);
    if (done) await ref.read(welcomeProvider.notifier).dismiss();
  }

  /// 第 [i] 段的进场：淡入，并从下方 [Gap.l] 处上移到位。减少动态效果时只淡入。
  Widget _rise(int i, Widget child) {
    final total = _enterTotal.inMicroseconds;
    final start = (_stagger * i).inMicroseconds / total;
    final end = (_stagger * i + Motion.enter).inMicroseconds / total;
    final t = CurvedAnimation(
      parent: _enter,
      curve: Interval(start, end, curve: Motion.enterCurve),
    );
    final reduced = Motion.reduced(context);
    return AnimatedBuilder(
      animation: t,
      builder: (context, child) => Opacity(
        opacity: t.value,
        child: Transform.translate(
          offset: Offset(0, reduced ? 0 : (1 - t.value) * Gap.l),
          child: child,
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    final s = media.size.width / _canvasWidth;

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
          backgroundColor: _redDeep,
          body: Stack(
            children: [
              const Positioned.fill(
                child: RepaintBoundary(child: CustomPaint(painter: _Backdrop())),
              ),
              Positioned.fill(child: _Hero(scale: s)),
              // 渐隐以下一直到屏幕底都是收尾色：底色的径向渐变在这一段还没到收尾色，
              // 不铺这一块，渐隐的下沿会留一道浅色的接缝。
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
              Positioned(
                left: 24,
                right: 24,
                bottom: media.padding.bottom + 34,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _rise(
                      0,
                      Text(
                        l10n.welcomeTitle,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 44,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                          letterSpacing: 44 * -0.02,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _rise(
                      1,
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
                    _rise(
                      2,
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          RucButton(
                            label: l10n.welcomeSignIn,
                            busy: _signingIn,
                            onPressed: _signIn,
                          ),
                          const SizedBox(height: Gap.xs),
                          TextButton(
                            onPressed: _signingIn
                                ? null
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
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
class _Hero extends StatefulWidget {
  const _Hero({required this.scale});

  final double scale;

  @override
  State<_Hero> createState() => _HeroState();
}

/// 每张磁贴在 Z 方向浮动的幅度与周期。
const _floatHeight = 18.0;
const _floatPeriod = Duration(seconds: 7);

class _HeroState extends State<_Hero> with SingleTickerProviderStateMixin {
  late final _float = AnimationController(vsync: this, duration: _floatPeriod);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 减少动态效果时静止。
    if (Motion.reduced(context)) {
      _float.stop();
    } else if (!_float.isAnimating) {
      _float.repeat();
    }
  }

  @override
  void dispose() {
    _float.dispose();
    super.dispose();
  }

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
    return Matrix4.diagonal3Values(widget.scale, widget.scale, 1)
      ..multiply(Matrix4.translationValues(origin.dx, origin.dy, 0))
      ..multiply(perspective)
      ..multiply(Matrix4.translationValues(center.dx - origin.dx, center.dy - origin.dy, 0))
      ..multiply(Matrix4.rotationX(50 * math.pi / 180))
      ..multiply(Matrix4.rotationZ(-30 * math.pi / 180))
      ..multiply(Matrix4.diagonal3Values(1.05, 1.05, 1.05))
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
                child: _Plane(float: _float),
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
  const _Plane({required this.float});

  final Animation<double> float;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    const course = CoursePalette.light;
    // 课程、成绩取课表色板里对应的那两档，电量取电量令牌，都按浅色主题。
    final courseTint = course[14];
    final gradeTint = course[9];
    const colors = RucColors.light;

    // 六张的浮动相位（秒）：课程、校园卡、电量、研讨室、成绩、周次。
    Widget card(int phase, _Sample sample) =>
        _Floating(float: float, phase: phase, child: _SampleCard(sample: sample));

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
              2,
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
              4,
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
              1,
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
              3,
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

/// 一张磁贴在 Z 方向的浮动：0 到 [_floatHeight] 之间往复，缓入缓出，按 [phase] 秒
/// 提前。
class _Floating extends StatelessWidget {
  const _Floating({required this.float, required this.phase, required this.child});

  final Animation<double> float;
  final int phase;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: float,
        builder: (context, child) {
          final cycle = float.value + phase / _floatPeriod.inSeconds;
          final z = _floatHeight * (1 - math.cos(2 * math.pi * cycle)) / 2;
          return Transform(transform: Matrix4.translationValues(0, 0, z), child: child);
        },
        // 内容本身不变：每帧只换外面的变换，不重画字。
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
        shadows: const [
          BoxShadow(color: Color(0x552A0508), offset: Offset(0, 30), blurRadius: 40),
        ],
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
