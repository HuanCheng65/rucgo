import 'package:flutter/material.dart';

import '../../../../design/motion.dart';
import '../../../../design/tokens.dart';
import 'ally_mark_path.dart';
import 'ally_colors.dart';

/// 「Remi Ally」的字标：「Remi」是界面的粗体，「Ally」手写，右上角斜放一个手写的 Preview。
///
/// [height] 是大写字母的高。字标当图形用，不跟系统字号放大。[reveal] 为真时出现那一下，
/// 手写的部分从左到右写出来。
class AllyMark extends StatelessWidget {
  const AllyMark({super.key, required this.height, this.reveal = false});

  final double height;
  final bool reveal;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final h = height;
    Widget script(double shown) => CustomPaint(
      size: Size(_ScriptPainter.widthAt(h), h * 1.2),
      painter: _ScriptPainter(
        height: h,
        ink: c.textPrimary,
        accent: dark ? allyAccentDark : allyAccentLight,
        shown: shown,
      ),
    );
    return Semantics(
      label: 'Remi Ally Preview',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              'Remi',
              textScaler: TextScaler.noScaling,
              style: context.type.pageTitle.copyWith(
                fontSize: h / 0.711,
                height: 1.2,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.02 * h / 0.711,
              ),
            ),
            SizedBox(width: h * 0.32),
            Baseline(
              baseline: h * 1.2,
              baselineType: TextBaseline.alphabetic,
              child: reveal && !Motion.reduced(context)
                  ? TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: const Duration(milliseconds: 900),
                      curve: Curves.easeInOutCubic,
                      builder: (_, shown, _) => script(shown),
                    )
                  : script(1),
            ),
          ],
        ),
      ),
    );
  }
}

/// 基线在画布的下缘，字的尾巴画到下面去。
class _ScriptPainter extends CustomPainter {
  _ScriptPainter({required this.height, required this.ink, required this.accent, required this.shown});

  final double height;
  final Color ink;
  final Color accent;
  final double shown;

  static final _ally = _parse(allyMarkPathData);
  static final _preview = _parse(previewMarkPathData);

  /// Preview 下面那一笔，画在 112×54 的格子里。
  static final _stroke = Path()
    ..moveTo(12, 45)
    ..cubicTo(34, 37, 68, 33, 101, 33)
    ..cubicTo(84, 35, 64, 38, 47, 43)
    ..cubicTo(60, 41, 72, 40.5, 83, 41);

  static const _badge = Size(112, 54);

  /// 手写的词比大写高一致的粗体看着小，放大一点。
  static double _allyScale(double h) => h / 1000 * 1.16;
  static double _allyWidth(double h) => 2425 * _allyScale(h);

  /// 字标小的时候 Preview 放大些，否则认不出。
  static double _badgeScale(double h) => h * 1.42 / _badge.height * (h < 20 ? 1.28 : h < 30 ? 1.08 : 1);

  static double widthAt(double h) => _allyWidth(h) + _badge.width * _badgeScale(h);

  @override
  void paint(Canvas canvas, Size size) {
    final h = height;
    if (shown < 1) {
      canvas.clipRect(Rect.fromLTRB(-h, -h, size.width * shown, size.height + h));
    }
    canvas
      ..save()
      ..translate(0, size.height)
      ..scale(_allyScale(h))
      ..drawPath(_ally, Paint()..color = ink)
      ..restore();

    final z = _badgeScale(h);
    final paint = Paint()..color = accent;
    canvas
      ..save()
      ..translate(_allyWidth(h) + h * 0.04, size.height - h * 0.93 - 22 * z)
      ..scale(z)
      ..drawPath(
        _stroke,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      )
      ..translate(56, 22)
      ..rotate(-7 * 3.141592653589793 / 180)
      ..scale(0.025)
      ..translate(-2200, 440)
      ..drawPath(_preview, paint)
      ..restore();
  }

  @override
  bool shouldRepaint(_ScriptPainter old) =>
      old.height != height || old.ink != ink || old.accent != accent || old.shown != shown;
}

Path _parse(String data) {
  final path = Path();
  var y = 0.0;
  for (final m in RegExp(r'([MLHQZ])([^MLHQZ]*)').allMatches(data)) {
    final n = [for (final v in RegExp(r'-?[\d.]+').allMatches(m[2]!)) double.parse(v[0]!)];
    switch (m[1]!) {
      case 'M':
        path.moveTo(n[0], y = n[1]);
      case 'L':
        path.lineTo(n[0], y = n[1]);
      case 'H':
        path.lineTo(n[0], y);
      case 'Q':
        path.quadraticBezierTo(n[0], n[1], n[2], y = n[3]);
      default:
        path.close();
    }
  }
  return path;
}
