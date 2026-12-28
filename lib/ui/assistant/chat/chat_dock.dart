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

/// 输入条上方左边那一枚与右边「回到最新」的高度。
const dockHeight = 44.0;

/// 输入条上方靠左的一枚玻璃胶囊：前面一个图标，一句话，点了去看。
class ChatDockItem extends StatelessWidget {
  const ChatDockItem({super.key, required this.leading, required this.label, required this.onTap});

  final Widget leading;
  final String label;

  /// 收到的是这一枚自己的 context，从它的位置展开时用。
  final void Function(BuildContext context) onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        child: RucPressScale(
          child: GestureDetector(
            onTap: () => onTap(context),
            child: GlassContainer(
              useOwnLayer: true,
              settings: floatingGlassSettings(context),
              quality: GlassQuality.standard,
              height: dockHeight,
              shape: const LiquidRoundedSuperellipse(borderRadius: dockHeight / 2),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: Gap.m, end: Gap.l),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: Gap.s,
                  children: [
                    leading,
                    Flexible(
                      child: RucSwitcher(
                        fast: true,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          label,
                          key: ValueKey(label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.label.copyWith(color: context.colors.textPrimary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}

/// 输入条上沿那一行写什么：图标、一句话，与叉。[cancel] 是叉叫什么，读屏用。
typedef OverInput = ({IconData icon, String label, String cancel, VoidCallback onCancel});

/// 刚做的一件事有什么结果，浮在输入条上方，过一会儿自己收起。
class ChatNotice extends StatelessWidget {
  const ChatNotice(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
        heightFactor: 1,
        child: Semantics(
          liveRegion: true,
          child: DecoratedBox(
            decoration: ShapeDecoration(color: context.colors.textPrimary, shape: const StadiumBorder()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l + 2, vertical: Gap.s + 2),
              child: Text(text, style: context.type.label.copyWith(color: context.colors.background)),
            ),
          ),
        ),
      );
}

/// 输入条里的「正在回复哪一条」。
class QuotedBar extends StatelessWidget {
  const QuotedBar(this.over, {super.key});

  final OverInput over;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border, width: 0.5))),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: Gap.l + 2, end: Gap.xs + 2),
        child: Row(
          children: [
            Icon(over.icon, size: 16, color: c.textSecondary),
            const SizedBox(width: Gap.s),
            Expanded(
              // 换了一条来回复：原地换字，不收起再展开。
              child: RucSwitcher(
                fast: true,
                alignment: Alignment.centerLeft,
                child: Text(
                  over.label,
                  key: ValueKey(over.label),
                  style: context.type.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            IconButton(
              tooltip: over.cancel,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              padding: EdgeInsets.zero,
              icon: Icon(Icons.close_rounded, size: 16, color: c.textSecondary),
              onPressed: over.onCancel,
            ),
          ],
        ),
      ),
    );
  }
}

/// 「回到最新」：玻璃圆钮，向下的箭头。
class BackToLatest extends StatelessWidget {
  const BackToLatest({super.key, required this.onTap, this.size = chipHeight});

  final double size;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = L10n.of(context).assistantBackToLatest;
    return Center(
      widthFactor: 1,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: RucPressScale(
        child: GlassButton(
          useOwnLayer: true,
          settings: floatingGlassSettings(context),
          quality: GlassQuality.standard,
          width: size,
          height: size,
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
