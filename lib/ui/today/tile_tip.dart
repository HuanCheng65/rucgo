import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';

/// 「今天」页第一次出现时挂在第一块磁贴下面的那条提示：怎么改磁贴。只出一次。
///
/// 深色气泡（正文色底、表面色字，与提示条同一对颜色），左上一个小三角指向上方的
/// 磁贴，右侧「知道了」。
class TileTip extends StatelessWidget {
  const TileTip({super.key, required this.onDismiss});

  final VoidCallback onDismiss;

  /// 小三角的高与它离气泡左缘的距离。
  static const arrowHeight = 6.0;
  static const _arrowLeft = 60.0;
  static const _arrowWidth = 14.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: _arrowLeft),
          child: Align(
            alignment: Alignment.centerLeft,
            child: CustomPaint(
              size: const Size(_arrowWidth, arrowHeight),
              painter: _Arrow(c.textPrimary),
            ),
          ),
        ),
        DecoratedBox(
          decoration: ShapeDecoration(color: c.textPrimary, shape: rucShape(Radii.control)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, Gap.xs, 11),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.todayTileTip,
                    style: t.rowTitle.copyWith(fontSize: 14, height: 1.4, color: c.surface),
                  ),
                ),
                const SizedBox(width: Gap.s),
                TextButton(
                  onPressed: onDismiss,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: Gap.s + 2),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: c.surface,
                    shape: rucShape(Radii.inner),
                  ),
                  child: Text(l10n.todayTileTipDismiss,
                      style: t.button.copyWith(fontSize: 14, color: c.surface)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Arrow extends CustomPainter {
  const _Arrow(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..moveTo(0, size.height)
        ..lineTo(size.width / 2, 0)
        ..lineTo(size.width, size.height)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_Arrow oldDelegate) => oldDelegate.color != color;
}
