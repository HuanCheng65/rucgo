import 'package:flutter/material.dart';

import '../../design/motion_kit.dart';

/// 可能带半分的一个数（学分、总评分）。
///
/// 小数位数没变就按位滚过去；「92.5」变成「95」这样位数变了，个位对不上个位，整个交替。
class CourseFigure extends StatelessWidget {
  const CourseFigure(this.text, {super.key, required this.style, this.alignment = Alignment.centerLeft});

  final String text;
  final TextStyle style;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => RucSwitcher(
        fast: true,
        alignment: alignment,
        child: RucNumberText(text, key: ValueKey(text.split('.').skip(1).join().length), style: style),
      );
}
