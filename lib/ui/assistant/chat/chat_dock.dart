/// 浮在输入条上方的几样：接着问的建议与示例、「回到最新」。
library;

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../../design/floating.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import 'chat_motion.dart';

/// 玻璃小件的高度。
const chipHeight = 36.0;

/// 「回到最新」：36 的玻璃圆钮，向下的箭头。
class BackToLatest extends StatelessWidget {
  const BackToLatest({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = L10n.of(context).assistantBackToLatest;
    return Center(
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: RucPressScale(
        child: GlassButton(
          useOwnLayer: true,
          settings: floatingGlassSettings(context),
          quality: GlassQuality.standard,
          width: chipHeight,
          height: chipHeight,
          interactionScale: 1,
          stretch: 0,
          label: label,
          onTap: onTap,
          icon: Icon(Icons.arrow_downward_rounded, size: 20, color: c.textPrimary),
        ),
        ),
      ),
    );
  }
}

/// 答完以后的一两条接着问、空页的示例：玻璃小块横排、排不下折行，逐个淡入、往上浮一点。点了直接发出。
class ChatSuggestions extends StatelessWidget {
  const ChatSuggestions({super.key, required this.suggestions, required this.onTap});

  final List<String> suggestions;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Wrap(
        spacing: Gap.s,
        runSpacing: Gap.s,
        children: [
          for (final (i, s) in suggestions.indexed)
            Staggered(
              index: i,
              child: _GlassChip(label: s, onTap: () => onTap(s)),
            ),
        ],
      ),
    );
  }
}

/// 浮在内容上的一枚玻璃小块，一句话。
class _GlassChip extends StatelessWidget {
  const _GlassChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return RucPressScale(
      child: GestureDetector(
        onTap: onTap,
        child: GlassContainer(
          useOwnLayer: true,
          settings: floatingGlassSettings(context),
          // 36pt 小胶囊与顶栏 40pt 玻璃按钮同档：轻量标准画质，避免打开助手时 4 枚
          // 示例小块逐个触发 toImageSync 形状贴图重绘与 4 路高开销折射。
          quality: GlassQuality.standard,
          height: chipHeight,
          shape: const LiquidRoundedSuperellipse(borderRadius: chipHeight / 2),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l),
            child: Center(
              widthFactor: 1,
              child: Text(label, style: t.rowMeta.copyWith(color: context.colors.textPrimary), maxLines: 1),
            ),
          ),
        ),
      ),
    );
  }
}
