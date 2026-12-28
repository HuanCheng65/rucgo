import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../agent/mail_draft.dart';
import '../../design/motion.dart';

/// 垫在一段文字底下的标记：Remi 改过的几处、写信页里选中的那一句、回答引用的那一段。
///
/// 自己排一遍同样的字算出位置，不用 [TextStyle.backgroundColor]：那个按整行的高度涂，行距大时
/// 上下两行的底色连成一片，也没有圆角。
class MailMarks extends StatefulWidget {
  const MailMarks({
    super.key,
    required this.text,
    required this.marks,
    required this.style,
    required this.color,
    required this.child,
    this.trailing = 0,
  });

  final String text;
  final List<MailMark> marks;

  /// 与 [child] 画字用的样式一致，否则对不上。
  final TextStyle style;
  final Color color;

  /// [child] 右边留给光标的宽度，排字时不占。
  final double trailing;
  final Widget child;

  @override
  State<MailMarks> createState() => _MailMarksState();
}

class _MailMarksState extends State<MailMarks> with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(vsync: this, duration: Motion.reveal, value: 1);
  late final _curve = CurvedAnimation(parent: _fade, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);

  /// 画着的标记。取消以后留着上一批，淡完为止。
  late var _marks = widget.marks;

  @override
  void didUpdateWidget(MailMarks old) {
    super.didUpdateWidget(old);
    if (widget.marks.isNotEmpty) {
      _marks = widget.marks;
      // 换了一批标记就重新淡入，看得出是刚改的。
      if (!listEquals(old.marks, widget.marks)) _fade.forward(from: 0);
    } else if (widget.text != old.text) {
      // 字也变了，旧标记的位置对不上，不留。
      _marks = const [];
    } else if (old.marks.isNotEmpty) {
      _fade.animateBack(0, duration: Motion.exit);
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _MarksPainter(
          text: widget.text,
          marks: _marks,
          style: DefaultTextStyle.of(context).style.merge(widget.style),
          color: widget.color,
          fade: _curve,
          scaler: MediaQuery.textScalerOf(context),
          direction: Directionality.of(context),
          trailing: widget.trailing,
        ),
        child: widget.child,
      );
}

class _MarksPainter extends CustomPainter {
  _MarksPainter({
    required this.text,
    required this.marks,
    required this.style,
    required this.color,
    required this.fade,
    required this.scaler,
    required this.direction,
    required this.trailing,
  }) : super(repaint: fade);

  final String text;
  final List<MailMark> marks;
  final TextStyle style;
  final Color color;
  final Animation<double> fade;
  final TextScaler scaler;
  final TextDirection direction;
  final double trailing;

  /// 色块的位置，按这么宽排出来的。淡入淡出期间不变，一封长信只排一次。
  List<RRect>? _blocks;
  double? _width;

  List<RRect> _layOut(double width) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
    )..layout(maxWidth: width - trailing);
    // 色块比字高出一点，行与行之间留着空。
    final half = scaler.scale(style.fontSize!) * 0.68;
    final blocks = <RRect>[];
    for (final m in marks) {
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: m.start.clamp(0, text.length), extentOffset: m.end.clamp(0, text.length)),
      );
      // 一行里字体不同的几段（中文夹数字）拼成一块。
      final lines = <Rect>[];
      for (final box in boxes) {
        final r = box.toRect();
        if (lines.isNotEmpty && (lines.last.center.dy - r.center.dy).abs() < half) {
          lines.last = lines.last.expandToInclude(r);
        } else {
          lines.add(r);
        }
      }
      for (final r in lines) {
        if (r.width <= 0) continue;
        blocks.add(RRect.fromRectAndRadius(
          Rect.fromLTRB(r.left - 1, r.center.dy - half, r.right + 1, r.center.dy + half),
          const Radius.circular(4),
        ));
      }
    }
    painter.dispose();
    return blocks;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (marks.isEmpty || fade.value == 0) return;
    if (_width != size.width) {
      _blocks = _layOut(size.width);
      _width = size.width;
    }
    final paint = Paint()..color = color.withValues(alpha: color.a * fade.value);
    for (final block in _blocks!) {
      canvas.drawRRect(block, paint);
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) =>
      text != old.text || !listEquals(marks, old.marks) || color != old.color || style != old.style || scaler != old.scaler || trailing != old.trailing;
}
