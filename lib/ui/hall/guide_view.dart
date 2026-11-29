import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../systems/hall/guide.dart';
import '../browser/browser.dart';

/// 指南式的正文：逐段排，加粗照留，链接可点（在应用内打开），图按本身大小。
class GuideView extends StatefulWidget {
  const GuideView({super.key, required this.blocks, this.card = true, this.style});

  final List<GuideBlock> blocks;

  /// 放在一块白底里（办事指南）；为假时直接排在页面底色上（表单里的说明）。
  final bool card;

  /// 正文字样；默认 [RucTypography.body]。
  final TextStyle? style;

  @override
  State<GuideView> createState() => _GuideViewState();
}

class _GuideViewState extends State<GuideView> {
  /// 链接的点按识别器要跟着页面释放。
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final tap in _taps) {
      tap.dispose();
    }
    super.dispose();
  }

  TextSpan _span(GuideRun run, TextStyle base, Color link) {
    final url = run.link;
    final style = base.copyWith(
      fontWeight: run.bold ? FontWeight.w700 : null,
      color: url == null ? null : link,
      decoration: url == null ? null : TextDecoration.underline,
    );
    if (url == null) return TextSpan(text: run.text, style: style);
    final tap = TapGestureRecognizer()..onTap = () => openInApp(context, url, run.text);
    _taps.add(tap);
    return TextSpan(text: run.text, style: style, recognizer: tap);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
    final body = widget.style ?? t.body;
    final column = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, block) in widget.blocks.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.m),
              child: switch (block) {
                GuideParagraph(:final runs) => Text.rich(
                    TextSpan(children: [for (final run in runs) _span(run, body, c.brand)]),
                    style: body,
                  ),
                // 图取不到（离线、图床失效）时留一个缺图的记号，让人知道这里本该有图。
                // 按图本身的大小排，不拉到满宽：指南里有附件图标这种小图。
                GuideImage(:final url) => Align(
                    alignment: Alignment.centerLeft,
                    child: RucNetworkImage(url,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: c.textTertiary)),
                  ),
              },
            ),
        ],
    );
    if (!widget.card) return column;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: column,
    );
  }
}
