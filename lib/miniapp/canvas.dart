/// 迷你应用的画布与环（2026-12-12 Echo 认可的写法）。
///
/// Canvas 是声明式的：应用交一组图形（Rect、Circle、Segment、Path、Label、Picture），坐标
/// 用逻辑像素，颜色只能用色调名字；这里用一个 CustomPainter 画，点按由 Flutter 判断落在
/// 哪个图形上（后画的在上面）。不给命令式的画笔。宽度跟着父级，应用要按宽度排版时，
/// Canvas 把量到的宽度经 onLayout 交给 JS（见 sdk/ui.ts 的 Canvas）。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../design/motion.dart';
import '../design/tokens.dart';
import 'motion_view.dart';
import 'render.dart';
import 'tree.dart';

// ---------------------------------------------------------------- 环

/// 环上的一段：占总量的多少、什么颜色。
typedef RingPart = ({double value, Color color});

/// 环：从正上方顺时针，一段或几段首尾相接，没占满的部分是底色。
class MiniRing extends StatefulWidget {
  const MiniRing({
    super.key,
    required this.parts,
    required this.max,
    required this.track,
    this.size = 72,
    this.thickness,
    this.child,
    this.animate = true,
  });

  final List<RingPart> parts;

  /// 一整圈是多少。
  final double max;
  final Color track;
  final double size;
  final double? thickness;
  final Widget? child;

  /// 数值变了时转过去（磁贴里不动）。
  final bool animate;

  @override
  State<MiniRing> createState() => _MiniRingState();
}

class _MiniRingState extends State<MiniRing> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter);
  late List<double> _from = _fractions;
  late List<double> _to = _fractions;

  List<double> get _fractions {
    final max = widget.max <= 0 ? 1.0 : widget.max;
    return [for (final p in widget.parts) (p.value / max).clamp(0.0, 1.0)];
  }

  @override
  void didUpdateWidget(MiniRing old) {
    super.didUpdateWidget(old);
    final next = _fractions;
    if (_listEquals(next, _to)) return;
    _from = _now;
    _to = next;
    if (!widget.animate || Motion.reduced(context)) {
      _from = next;
      return;
    }
    _controller
      ..duration = Motion.of(context, Motion.enter)
      ..forward(from: 0);
  }

  List<double> get _now {
    final t = Motion.enterCurve.transform(_controller.isAnimating ? _controller.value : 1);
    return [for (var i = 0; i < _to.length; i++) ui.lerpDouble(i < _from.length ? _from[i] : 0, _to[i], t)!];
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final thickness = widget.thickness ?? math.max(4.0, widget.size * .11);
    return SizedBox.square(
      dimension: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) => CustomPaint(
          painter: _RingPainter(
            fractions: _now,
            colors: [for (final p in widget.parts) p.color],
            track: widget.track,
            thickness: thickness,
          ),
          child: child,
        ),
        child: widget.child == null
            ? null
            : Center(
                child: Padding(
                  padding: EdgeInsets.all(thickness + 2),
                  child: FittedBox(fit: BoxFit.scaleDown, child: widget.child),
                ),
              ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.fractions, required this.colors, required this.track, required this.thickness});

  final List<double> fractions;
  final List<Color> colors;
  final Color track;
  final double thickness;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(thickness / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness;
    canvas.drawArc(rect, 0, math.pi * 2, false, paint..color = track);
    final total = fractions.fold(0.0, (a, b) => a + b);
    if (total <= 0) return;
    // 几段之间留一道缝；端头是圆的，缝要把圆头让出来。
    final radius = rect.width / 2;
    final cap = thickness / 2 / radius;
    final several = fractions.where((f) => f > 0).length > 1;
    final gap = several ? cap * 2 + 2 / radius : 0.0;
    final full = total >= .999;
    var start = -math.pi / 2;
    final scale = total > 1 ? 1 / total : 1.0;
    for (final (i, f) in fractions.indexed) {
      if (f <= 0) continue;
      final sweep = f * scale * math.pi * 2;
      // 只有一段且满一圈：画整圈，不留圆头接缝。
      if (!several && full) {
        canvas.drawArc(rect, 0, math.pi * 2, false, paint..color = colors[i]);
        return;
      }
      final drawn = math.max(0.0, sweep - (several ? gap : 0));
      if (drawn > 0 || !several) {
        canvas.drawArc(
          rect,
          start + (several ? gap / 2 : 0),
          math.max(drawn, 0.0001),
          false,
          paint
            ..color = colors[i]
            ..strokeCap = StrokeCap.round,
        );
      }
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      !_listEquals(old.fractions, fractions) ||
      !_listEquals(old.colors, colors) ||
      old.track != track ||
      old.thickness != thickness;
}

/// 节点上的环：value/max 一段，或 segments 几段（没给 max 时几段合起来是一整圈）。
List<RingPart> miniRingParts(Map<String, Object?> props, RucColors c) {
  final fallback = [c.textPrimary, c.brand, c.positive, c.warning, c.textTertiary];
  if (props['segments'] case final List<Object?> list) {
    return [
      for (final (i, s) in list.whereType<Map<Object?, Object?>>().indexed)
        if (s['value'] case final num v)
          (value: v.toDouble(), color: miniColor(c, s['tone'] as String?) ?? fallback[i % fallback.length]),
    ];
  }
  return [
    if (props['value'] case final num v) (value: v.toDouble(), color: miniColor(c, props['tone'] as String?) ?? c.textPrimary),
  ];
}

double miniRingMax(Map<String, Object?> props, List<RingPart> parts) => switch (props['max']) {
      final num m => m.toDouble(),
      _ when props['segments'] is List => parts.fold(0.0, (a, p) => a + p.value),
      _ => 100,
    };

// ---------------------------------------------------------------- 画布

class MiniCanvas extends StatefulWidget {
  const MiniCanvas(this.n, this.r, {super.key});

  final MiniNode n;
  final MiniRenderer r;

  @override
  State<MiniCanvas> createState() => _MiniCanvasState();
}

class _MiniCanvasState extends State<MiniCanvas> with TickerProviderStateMixin {
  double? _reported;

  /// 按着的（松开后正在恢复的）那个图形，与按下去多深。
  int? _pressed;
  late final _press = AnimationController(vsync: this, duration: Motion.press);

  /// 等来的图片各自淡入。现成的不在里面。
  final _arrive = <String, AnimationController>{};
  final _images = <String, ui.Image>{};
  final _loading = <String, (ImageStream, ImageStreamListener)>{};
  final _finding = <String>{};

  @override
  void dispose() {
    for (final (stream, listener) in _loading.values) {
      stream.removeListener(listener);
    }
    for (final image in _images.values) {
      image.dispose();
    }
    for (final a in _arrive.values) {
      a.dispose();
    }
    _press.dispose();
    super.dispose();
  }

  void _down(int? i) {
    if (i == null) return;
    setState(() => _pressed = i);
    _press.forward();
  }

  void _report(double width) {
    final id = widget.n.handler('onLayout');
    if (id == null || width == _reported || !width.isFinite) return;
    _reported = width;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.r.send(id, width);
    });
  }

  /// 图片：应用的图片句柄（media:）或网址。拿到前不画。
  void _want(String src) {
    if (_images.containsKey(src) || _loading.containsKey(src) || _finding.contains(src)) return;
    final uri = Uri.tryParse(src);
    if (uri == null) return;
    ImageProvider? provider;
    if (uri.isScheme('https') || uri.isScheme('http')) {
      provider = NetworkImage(src);
    } else if (uri.isScheme('media') && widget.r.media != null) {
      final media = widget.r.media!;
      final file = media.now(uri.path);
      if (file == null) {
        _finding.add(src);
        unawaited(media.find(uri.path).then((f) {
          if (!mounted || f == null) return;
          _finding.remove(src);
          _resolve(src, FileImage(f));
        }));
        return;
      }
      provider = FileImage(file);
    }
    if (provider != null) _resolve(src, provider);
  }

  void _resolve(String src, ImageProvider provider) {
    final stream = provider.resolve(createLocalImageConfiguration(context));
    var waited = false;
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      stream.removeListener(listener);
      _loading.remove(src);
      if (!mounted) {
        info.dispose();
        return;
      }
      if (waited) _arrive[src] = AnimationController(vsync: this, duration: Motion.enter)..forward();
      setState(() => _images[src] = info.image.clone());
      info.dispose();
    }, onError: (_, _) {
      stream.removeListener(listener);
    });
    _loading[src] = (stream, listener);
    stream.addListener(listener);
    waited = true;
  }

  @override
  Widget build(BuildContext context) => widget.n.children.any(MiniMotionProps.needed)
      ? RepaintBoundary(
          child: MiniMotionProps(motions: widget.r.motions, nodes: widget.n.children, builder: _paint),
        )
      : _paint(context, widget.n.children);

  Widget _paint(BuildContext context, List<MiniNode> nodes) {
    final c = context.colors;
    final base = DefaultTextStyle.of(context).style;
    final height = widget.n.number('height')?.toDouble() ?? 200;
    final shapes = [for (final s in nodes) ?_shape(s, c, base)];
    for (final s in shapes) {
      if (s is _Picture) _want(s.src);
    }
    final pressable = shapes.any((s) => s.press != null);
    return LayoutBuilder(builder: (context, constraints) {
      _report(constraints.maxWidth.roundToDouble());
      Widget paint = CustomPaint(
        size: Size(constraints.maxWidth.isFinite ? constraints.maxWidth : 0, height),
        painter: _CanvasPainter(shapes, _images, _arrive, _pressed, _press),
      );
      if (widget.n.str('label') case final label?) {
        paint = Semantics(label: label, image: true, child: paint);
      }
      if (!pressable) return paint;
      int? hit(Offset p) {
        for (var i = shapes.length - 1; i >= 0; i--) {
          if (shapes[i].press != null && shapes[i].contains(p)) return i;
        }
        return null;
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => _down(hit(d.localPosition)),
        onTapCancel: _press.reverse,
        onTapUp: (d) {
          final i = hit(d.localPosition);
          _press.reverse();
          if (i != null) widget.r.send(shapes[i].press!);
        },
        child: paint,
      );
    });
  }

  _Shape? _shape(MiniNode s, RucColors c, TextStyle base) {
    double d(String k, [double or = 0]) => s.number(k)?.toDouble() ?? or;
    Color? tone(String k) => miniMotionColor(c, s.props[k]);
    final opacity = (s.number('opacity')?.toDouble() ?? 1).clamp(0.0, 1.0);
    final press = s.handler('onPress');
    final stroke = tone('stroke');
    final strokeWidth = d('strokeWidth', 1);
    // 只给了描边就不填；什么都没给填主色。
    final fill = tone('tone') ?? (stroke == null ? c.textPrimary : null);
    switch (s.type) {
      case 'Rect':
        final radius = switch (s.props['radius']) {
          final num r => r.toDouble(),
          final String name => miniRadius(name),
          _ => 0.0,
        };
        return _Rect(
          RRect.fromRectAndRadius(Rect.fromLTWH(d('x'), d('y'), d('w'), d('h')), Radius.circular(radius)),
          fill: fill,
          stroke: stroke,
          strokeWidth: strokeWidth,
          opacity: opacity,
          press: press,
        );
      case 'Circle':
        return _Circle(Offset(d('cx'), d('cy')), d('r'),
            fill: fill, stroke: stroke, strokeWidth: strokeWidth, opacity: opacity, press: press);
      case 'Segment':
        return _Segment(Offset(d('x1'), d('y1')), Offset(d('x2'), d('y2')),
            color: tone('tone') ?? c.textTertiary,
            width: d('width', 1),
            dash: switch (s.props['dash']) {
              true => 4.0,
              final num n when n > 0 => n.toDouble(),
              _ => null,
            },
            opacity: opacity,
            press: press);
      case 'Path':
        final path = parseSvgPath(s.str('d') ?? '');
        return _PathShape(path, fill: fill, stroke: stroke, strokeWidth: strokeWidth, opacity: opacity, press: press);
      case 'Label':
        var style = base
            .merge(miniRole(context.type, s.str('role') ?? 'bodySmall'))
            .copyWith(color: tone('tone') ?? c.textPrimary);
        if (s.flag('numeric')) style = style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
        if (s.flag('bold')) style = style.copyWith(fontWeight: FontWeight.w600);
        final align = switch (s.str('align')) {
          'center' => TextAlign.center,
          'end' => TextAlign.right,
          _ => TextAlign.left,
        };
        final maxWidth = s.number('maxWidth')?.toDouble();
        final tp = TextPainter(
          text: TextSpan(text: s.str('text') ?? miniText(s), style: style),
          textDirection: TextDirection.ltr,
          textAlign: align,
          maxLines: s.number('maxLines')?.toInt(),
          ellipsis: '…',
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: maxWidth ?? double.infinity);
        // x 是哪一边由 align 定：start 左边、center 中间、end 右边。y 是上沿，middle 时是中线。
        final w = maxWidth ?? tp.width;
        final left = switch (align) {
          TextAlign.center => d('x') - w / 2,
          TextAlign.right => d('x') - w,
          _ => d('x'),
        };
        final top = s.str('valign') == 'middle' ? d('y') - tp.height / 2 : d('y');
        return _Label(tp, Offset(left, top), w, opacity: opacity, press: press);
      case 'Picture':
        final src = s.str('src');
        if (src == null) return null;
        final radius = switch (s.props['radius']) {
          final num r => r.toDouble(),
          final String name => miniRadius(name),
          _ => 0.0,
        };
        return _Picture(src, RRect.fromRectAndRadius(Rect.fromLTWH(d('x'), d('y'), d('w'), d('h')), Radius.circular(radius)),
            opacity: opacity, press: press);
    }
    return null;
  }
}

// ---- 图形 ----

sealed class _Shape {
  const _Shape({required this.opacity, required this.press});

  final double opacity;
  final int? press;

  void paint(Canvas canvas, double alpha, Map<String, ui.Image> images);

  bool contains(Offset p);

  /// 太小的图形手指点不准：判断时至少按 44 见方算。
  static bool roomy(Rect r, Offset p) {
    final dx = math.max(0.0, (44 - r.width) / 2), dy = math.max(0.0, (44 - r.height) / 2);
    return Rect.fromLTRB(r.left - dx, r.top - dy, r.right + dx, r.bottom + dy).contains(p);
  }
}

Paint _fill(Color c, double a) => Paint()..color = c.withValues(alpha: c.a * a);

Paint _stroke(Color c, double width, double a) => Paint()
  ..color = c.withValues(alpha: c.a * a)
  ..style = PaintingStyle.stroke
  ..strokeWidth = width;

class _Rect extends _Shape {
  const _Rect(this.rect,
      {required this.fill, required this.stroke, required this.strokeWidth, required super.opacity, required super.press});

  final RRect rect;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, double alpha, _) {
    if (fill case final f?) canvas.drawRRect(rect, _fill(f, alpha));
    if (stroke case final s?) canvas.drawRRect(rect.deflate(strokeWidth / 2), _stroke(s, strokeWidth, alpha));
  }

  @override
  bool contains(Offset p) => rect.contains(p) || _Shape.roomy(rect.outerRect, p) && rect.outerRect.shortestSide < 44;
}

class _Circle extends _Shape {
  const _Circle(this.center, this.radius,
      {required this.fill, required this.stroke, required this.strokeWidth, required super.opacity, required super.press});

  final Offset center;
  final double radius;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, double alpha, _) {
    if (fill case final f?) canvas.drawCircle(center, radius, _fill(f, alpha));
    if (stroke case final s?) canvas.drawCircle(center, radius - strokeWidth / 2, _stroke(s, strokeWidth, alpha));
  }

  @override
  bool contains(Offset p) => (p - center).distance <= math.max(radius, 22);
}

class _Segment extends _Shape {
  const _Segment(this.a, this.b,
      {required this.color, required this.width, required this.dash, required super.opacity, required super.press});

  final Offset a;
  final Offset b;
  final Color color;
  final double width;
  final double? dash;

  @override
  void paint(Canvas canvas, double alpha, _) {
    final paint = _stroke(color, width, alpha)..strokeCap = StrokeCap.round;
    final dash = this.dash;
    if (dash == null) {
      canvas.drawLine(a, b, paint);
      return;
    }
    paint.strokeCap = StrokeCap.butt;
    final length = (b - a).distance;
    if (length == 0) return;
    final dir = (b - a) / length;
    for (var t = 0.0; t < length; t += dash * 2) {
      canvas.drawLine(a + dir * t, a + dir * math.min(t + dash, length), paint);
    }
  }

  @override
  bool contains(Offset p) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    final t = len2 == 0 ? 0.0 : (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance <= math.max(width / 2, 12);
  }
}

class _PathShape extends _Shape {
  const _PathShape(this.path,
      {required this.fill, required this.stroke, required this.strokeWidth, required super.opacity, required super.press});

  final Path path;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, double alpha, _) {
    if (fill case final f?) canvas.drawPath(path, _fill(f, alpha));
    if (stroke case final s?) {
      canvas.drawPath(
          path,
          _stroke(s, strokeWidth, alpha)
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool contains(Offset p) => fill != null ? path.contains(p) : _Shape.roomy(path.getBounds(), p);
}

class _Label extends _Shape {
  const _Label(this.tp, this.at, this.width, {required super.opacity, required super.press});

  final TextPainter tp;
  final Offset at;
  final double width;

  @override
  void paint(Canvas canvas, double alpha, _) {
    if (alpha >= 1) {
      tp.paint(canvas, at);
      return;
    }
    canvas.saveLayer(at & Size(width, tp.height), Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
    tp.paint(canvas, at);
    canvas.restore();
  }

  @override
  bool contains(Offset p) => _Shape.roomy(at & Size(width, tp.height), p);
}

class _Picture extends _Shape {
  const _Picture(this.src, this.rect, {required super.opacity, required super.press});

  final String src;
  final RRect rect;

  @override
  void paint(Canvas canvas, double alpha, Map<String, ui.Image> images) {
    final image = images[src];
    if (image == null) return;
    canvas.save();
    canvas.clipRRect(rect);
    // 铺满，多出来的裁掉。
    final size = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, size, rect.outerRect.size);
    final source = Alignment.center.inscribe(fitted.source, Offset.zero & size);
    canvas.drawImageRect(image, source, rect.outerRect,
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, alpha)
          ..filterQuality = FilterQuality.medium);
    canvas.restore();
  }

  @override
  bool contains(Offset p) => _Shape.roomy(rect.outerRect, p);
}

class _CanvasPainter extends CustomPainter {
  _CanvasPainter(this.shapes, this.images, this.arrive, this.pressed, this.press)
      : _imageCount = images.length,
        super(repaint: Listenable.merge([press, ...arrive.values]));

  final List<_Shape> shapes;
  final Map<String, ui.Image> images;
  final Map<String, Animation<double>> arrive;
  final int? pressed;
  final Animation<double> press;
  final int _imageCount;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    for (final (i, s) in shapes.indexed) {
      // 按下时淡一点。
      final dim = i == pressed ? 1 - .4 * Motion.pressCurve.transform(press.value) : 1;
      final shown = switch (s) {
        _Picture(:final src) => Motion.enterCurve.transform(arrive[src]?.value ?? 1),
        _ => 1,
      };
      s.paint(canvas, s.opacity * dim * shown, images);
    }
  }

  @override
  bool shouldRepaint(_CanvasPainter old) =>
      !identical(old.shapes, shapes) || old.pressed != pressed || old._imageCount != _imageCount;
}

// ---------------------------------------------------------------- SVG 路径

final _pathToken = RegExp(r'[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

/// 解析 SVG 的 d：M L H V C S Q T A Z（大小写都认）。认不出的部分略过。
Path parseSvgPath(String d) {
  final path = Path();
  final tokens = [for (final m in _pathToken.allMatches(d)) m[0]!];
  var i = 0;
  var cmd = '';
  var cur = Offset.zero, start = Offset.zero;
  Offset? lastCubic, lastQuad;
  bool isNum(int k) => k < tokens.length && !RegExp(r'^[A-Za-z]$').hasMatch(tokens[k]);
  double next() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    if (!isNum(i)) {
      cmd = tokens[i++];
      if (cmd == 'Z' || cmd == 'z') {
        path.close();
        cur = start;
        lastCubic = lastQuad = null;
        continue;
      }
    }
    if (!isNum(i)) {
      // 命令后面缺数字：跳过。
      if (i < tokens.length && tokens[i] == cmd) i++;
      continue;
    }
    final rel = cmd == cmd.toLowerCase();
    Offset pt(double x, double y) => rel ? cur + Offset(x, y) : Offset(x, y);
    try {
      switch (cmd.toUpperCase()) {
        case 'M':
          cur = start = pt(next(), next());
          path.moveTo(cur.dx, cur.dy);
          // M 后面接着的坐标对按 L 算。
          cmd = rel ? 'l' : 'L';
          lastCubic = lastQuad = null;
        case 'L':
          cur = pt(next(), next());
          path.lineTo(cur.dx, cur.dy);
          lastCubic = lastQuad = null;
        case 'H':
          final x = next();
          cur = Offset(rel ? cur.dx + x : x, cur.dy);
          path.lineTo(cur.dx, cur.dy);
          lastCubic = lastQuad = null;
        case 'V':
          final y = next();
          cur = Offset(cur.dx, rel ? cur.dy + y : y);
          path.lineTo(cur.dx, cur.dy);
          lastCubic = lastQuad = null;
        case 'C':
          final c1 = pt(next(), next()), c2 = pt(next(), next()), end = pt(next(), next());
          path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
          lastCubic = c2;
          lastQuad = null;
          cur = end;
        case 'S':
          final c1 = lastCubic == null ? cur : cur * 2 - lastCubic;
          final c2 = pt(next(), next()), end = pt(next(), next());
          path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
          lastCubic = c2;
          lastQuad = null;
          cur = end;
        case 'Q':
          final c1 = pt(next(), next()), end = pt(next(), next());
          path.quadraticBezierTo(c1.dx, c1.dy, end.dx, end.dy);
          lastQuad = c1;
          lastCubic = null;
          cur = end;
        case 'T':
          final c1 = lastQuad == null ? cur : cur * 2 - lastQuad;
          final end = pt(next(), next());
          path.quadraticBezierTo(c1.dx, c1.dy, end.dx, end.dy);
          lastQuad = c1;
          lastCubic = null;
          cur = end;
        case 'A':
          final rx = next(), ry = next(), rotation = next(), large = next() != 0, sweep = next() != 0;
          final end = pt(next(), next());
          path.arcToPoint(end,
              radius: Radius.elliptical(rx, ry), rotation: rotation, largeArc: large, clockwise: sweep);
          lastCubic = lastQuad = null;
          cur = end;
        default:
          i++;
      }
    } on Object {
      // 数字不够：到此为止。
      break;
    }
  }
  return path;
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
