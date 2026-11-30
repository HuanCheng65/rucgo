import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';

/// 输入条一行时的高度。
const composerMinHeight = 56.0;

/// 最多长到几行，再多就在框里滚。
const _maxLines = 5;

/// 发送键的直径。
const _button = 44.0;

/// 底部的输入条。浮在内容上，所以用玻璃。
///
/// 随内容长高，最多 [_maxLines] 行；一行时两头圆，超过一行改用 [Radii.field]，高高的一
/// 块还两头圆就成了药丸。发送键没有内容时缩小、淡出，有了内容弹出来；进行中原地换
/// 成停止键。
class AssistantComposer extends StatelessWidget {
  const AssistantComposer({
    super.key,
    required this.controller,
    required this.focus,
    required this.busy,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final bool busy;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final style = t.rowTitle;
    final scaler = MediaQuery.textScalerOf(context);
    const end = (composerMinHeight - _button) / 2;
    const start = Gap.l + 2;
    return LayoutBuilder(
      builder: (context, constraints) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final empty = controller.text.trim().isEmpty;
          // 量一下现在要排几行：超过一行就换圆角。按输入框实际的宽度量，与它自己的折行一致。
          final painter = TextPainter(
            text: TextSpan(text: controller.text.isEmpty ? ' ' : controller.text, style: style),
            textDirection: Directionality.of(context),
            textScaler: scaler,
          )..layout(maxWidth: constraints.maxWidth - start - Gap.s - _button - end);
          final lines = painter.computeLineMetrics();
          final lineHeight = lines.first.height;
          final multi = lines.length > 1;
          painter.dispose();
          // 一行时字在条里竖直居中。
          final vertical = (composerMinHeight - lineHeight) / 2;
          return TweenAnimationBuilder<double>(
            tween: Tween(end: multi ? Radii.field : composerMinHeight / 2),
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            builder: (context, radius, child) => GlassContainer(
              useOwnLayer: true,
              settings: floatingGlassSettings(context),
              quality: floatingGlassQuality,
              shape: LiquidRoundedSuperellipse(borderRadius: radius),
              child: child,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: composerMinHeight),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(start, vertical, 0, vertical),
                      child: TextField(
                        controller: controller,
                        focusNode: focus,
                        style: style,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.send,
                        onSubmitted: busy ? null : onSend,
                        minLines: 1,
                        maxLines: _maxLines,
                        decoration: InputDecoration.collapsed(
                          hintText: l10n.assistantInputHint,
                          hintStyle: style.copyWith(color: c.textTertiary),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: Gap.s),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, end, end, end),
                    child: _SendButton(
                      busy: busy,
                      shown: busy || !empty,
                      label: busy ? l10n.assistantStop : l10n.assistantSend,
                      onTap: busy ? onStop : () => onSend(controller.text),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 发送键：44 的实心圆，主色底。没有内容时缩到 0.6、淡出，有内容时弹出来；进行中箭
/// 头原地淡出、缩到 0.8，停止方块同时淡入、从 0.8 长到原大。减少动态效果时只淡入淡出。
class _SendButton extends StatelessWidget {
  const _SendButton({required this.busy, required this.shown, required this.label, required this.onTap});

  final bool busy;
  final bool shown;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduced = Motion.reduced(context);
    Widget icon(IconData data, bool on) => AnimatedOpacity(
          opacity: on ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedScale(
            scale: on || reduced ? 1 : 0.8,
            duration: Motion.enter,
            curve: Motion.enterCurve,
            child: Icon(data, size: 22, color: c.surface),
          ),
        );
    return Semantics(
      button: true,
      enabled: shown,
      label: label,
      excludeSemantics: true,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: shown ? Motion.enter : Motion.exit,
          curve: shown ? Motion.enterCurve : Motion.exitCurve,
          child: AnimatedScale(
            scale: shown || reduced ? 1 : 0.6,
            duration: shown ? Motion.enter : Motion.exit,
            curve: shown ? Motion.enterCurve : Motion.exitCurve,
            child: RucPressScale(
              enabled: shown,
              child: GestureDetector(
                onTap: onTap,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: c.textPrimary, shape: BoxShape.circle),
                  child: SizedBox.square(
                    dimension: _button,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        icon(Icons.arrow_upward_rounded, !busy),
                        icon(Icons.stop_rounded, busy),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
