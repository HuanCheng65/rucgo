import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/tokens.dart';

/// 收着的过程那一行。
class FoldRow extends StatelessWidget {
  const FoldRow({super.key, required this.label, required this.open, required this.onTap, this.small = false});

  final String label;
  final bool open;
  final VoidCallback onTap;

  /// 夹在一项的几步中间，字与它们一样大。
  final bool small;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      expanded: open,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          // 能点的东西点击区不小于 44 高。
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Flexible(
                child: Text(label, style: small
                      ? context.type.label.copyWith(fontWeight: FontWeight.w400, height: 21 / 14, color: c.textSecondary)
                      : context.type.body.copyWith(height: 22 / 15, color: c.textSecondary)),
              ),
              const SizedBox(width: Gap.s),
              AnimatedRotation(
                turns: open ? 0.25 : 0,
                duration: Motion.of(context, Motion.enter),
                curve: Motion.enterCurve,
                child: Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
