import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import '../../../../design/menu.dart';
import '../../../../design/motion.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/chat_log.dart' show MessageReacted;

/// 对话里一条两侧各让出多少：用户的靠右，Remi 的靠左，一眼看出是谁说的。
const mineInset = EdgeInsetsDirectional.only(start: pageInset + 56, end: pageInset);
const remiInset = EdgeInsetsDirectional.only(start: pageInset, end: pageInset + 36);

/// 长按一条能做的。不能做的为空，菜单里就没有。
class BubbleActions {
  const BubbleActions({this.onReply, this.onEdit, this.copy, this.onTrace, this.onReact, this.reacted});

  /// 回复这一条：长按选「回复」，或向右滑。
  final VoidCallback? onReply;

  /// 改这一条：用户自己刚发的。
  final VoidCallback? onEdit;

  /// 「复制」写进剪贴板的文字。
  final String? copy;

  /// 看这一条的过程。
  final VoidCallback? onTrace;

  /// 点一个表情，点的是 [reacted]（已经点了的）就取消。
  final ValueChanged<String>? onReact;
  final String? reacted;

  static const none = BubbleActions();

  bool get isEmpty => onReply == null && onEdit == null && copy == null && onTrace == null && onReact == null;
}

/// 对话里的一只气泡。[mine] 是用户说的。
///
/// 上面可以写一行名字：说的是单独办的哪件事，或是什么（每日简报）。能点的后面有箭头。
class Bubble extends StatelessWidget {
  const Bubble({
    super.key,
    required this.child,
    this.mine = false,
    this.name,
    this.onName,
    this.actions = BubbleActions.none,
    this.reaction,
    this.edited = false,
  });

  final bool mine;
  final String? name;

  /// 点了名字。收到的是这只气泡的 context，从它的位置展开时用。
  final void Function(BuildContext context)? onName;
  final BubbleActions actions;

  /// 贴在下沿的表情：Remi 的气泡上是用户点的，用户的气泡上是 Remi 加的。
  final String? reaction;

  /// 发出以后改过。
  final bool edited;
  final Widget child;

  static const radius = Radii.card;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bubble = Builder(
      builder: (context) => DecoratedBox(
        decoration: ShapeDecoration(color: mine ? c.bubble : c.surface, shape: rucShape(radius)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (name case final name?) BubbleLink(name, strong: true, onTap: onName == null ? null : () => onName!(context)),
              child,
            ],
          ),
        ),
      ),
    );
    final body = _Reacted(
      mine: mine,
      emoji: reaction,
      onRemove: mine || actions.onReact == null ? null : () => actions.onReact!(reaction!),
      child: bubble,
    );
    final row = Padding(
      padding: mine ? mineInset : remiInset,
      child: actions.isEmpty
          ? Align(alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart, child: body)
          : _SwipeToReply(
              onReply: actions.onReply,
              child: Align(
                alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
                child: _LongPress(actions: actions, mine: mine, child: body),
              ),
            ),
    );
    if (!edited) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: mineInset.add(const EdgeInsetsDirectional.only(top: Gap.xs, end: Gap.m + 2)),
          child: Text(
            L10n.of(context).messageEdited,
            textAlign: TextAlign.end,
            style: context.type.rowMeta.copyWith(color: c.textTertiary),
          ),
        ),
      ],
    );
  }
}

/// 气泡下沿的表情：一半压在气泡上，下面让出它伸出去的那一截。[onRemove] 不为空时点了取消。
class _Reacted extends StatelessWidget {
  const _Reacted({required this.mine, required this.emoji, required this.onRemove, required this.child});

  /// 伸到气泡外面多少。
  static const _out = 21.0;

  final bool mine;
  final String? emoji;
  final VoidCallback? onRemove;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = L10n.of(context);
    return Stack(
      children: [
        AnimatedPadding(
          padding: EdgeInsets.only(bottom: emoji == null ? 0 : _out),
          duration: Motion.of(context, Motion.enter),
          curve: Motion.enterCurve,
          child: child,
        ),
        PositionedDirectional(
          start: mine ? null : Gap.m + 2,
          end: mine ? Gap.m + 2 : null,
          bottom: 0,
          child: RucSwitcher(
            scale: true,
            alignment: Alignment.center,
            child: switch (emoji) {
              null => const SizedBox.shrink(key: ValueKey('none')),
              final emoji => Semantics(
                  key: ValueKey(emoji),
                  button: onRemove != null,
                  label: mine ? l10n.reactionOfRemi(emoji) : l10n.reactionRemove(emoji),
                  excludeSemantics: true,
                  onTap: onRemove,
                  child: GestureDetector(
                    onTap: onRemove,
                    child: Container(
                      width: 34,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(
                        color: c.surface,
                        shape: StadiumBorder(
                          side: BorderSide(color: c.background, width: 2, strokeAlign: BorderSide.strokeAlignOutside),
                        ),
                      ),
                      child: Text(emoji, style: const TextStyle(fontSize: 15, height: 1), textScaler: TextScaler.noScaling),
                    ),
                  ),
                ),
            },
          ),
        ),
      ],
    );
  }
}

/// 气泡里能点的一行小字：顶上的名字、末尾的来源。
class BubbleLink extends StatelessWidget {
  const BubbleLink(this.label, {super.key, this.strong = false, this.onTap});

  final String label;
  final bool strong;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final row = Padding(
      padding: strong ? const EdgeInsets.only(bottom: 2) : const EdgeInsets.only(top: Gap.xs + 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.rowMeta.copyWith(
                height: 20 / 13,
                fontWeight: strong ? FontWeight.w500 : null,
                color: c.textSecondary,
              ),
            ),
          ),
          if (onTap != null) Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
        ],
      ),
    );
    if (onTap == null) return row;
    return Semantics(
      button: true,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: row),
    );
  }
}

class _LongPress extends StatelessWidget {
  const _LongPress({required this.actions, required this.mine, required this.child});

  final bool mine;

  final BubbleActions actions;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Semantics(
      customSemanticsActions: {
        CustomSemanticsAction(label: l10n.messageReply): ?actions.onReply,
      },
      child: RucLongPressMenu(
        semanticLabel: l10n.chatMore,
        alignEnd: mine,
        emojis: switch (actions.onReact) {
          null => null,
          final onReact => RucMenuEmojis(
              labels: {
                '👍': l10n.reactLike,
                '❤️': l10n.reactLove,
                '😄': l10n.reactHappy,
                '🎉': l10n.reactCelebrate,
                MessageReacted.dislike: l10n.reactDislike,
              },
              current: actions.reacted,
              onPick: onReact,
            ),
        },
        groups: () => [
          [
            if (actions.onReply case final reply?)
              RucMenuItem(icon: Icons.reply_rounded, label: l10n.messageReply, onTap: reply),
            if (actions.onEdit case final edit?)
              RucMenuItem(icon: Icons.edit_outlined, label: l10n.messageEdit, onTap: edit),
            if (actions.copy case final text?)
              RucMenuItem(
                icon: Icons.copy_rounded,
                label: l10n.messageCopy,
                onTap: () => Clipboard.setData(ClipboardData(text: text)),
              ),
            if (actions.onTrace case final trace?)
              RucMenuItem(icon: Icons.format_list_bulleted_rounded, label: l10n.messageTrace, onTap: trace),
          ],
        ],
        builder: (context, open) => GestureDetector(
          onLongPress: () {
            HapticFeedback.mediumImpact();
            open();
          },
          child: child,
        ),
      ),
    );
  }
}

/// 向右滑回复：跟着手指走，越拉越沉，左边露出回复的图标；过了线震一下，松手就是回复这一条。
class _SwipeToReply extends StatefulWidget {
  const _SwipeToReply({required this.onReply, required this.child});

  final VoidCallback? onReply;
  final Widget child;

  @override
  State<_SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<_SwipeToReply> with SingleTickerProviderStateMixin {
  /// 手指拉过这么远，松手就是回复。
  static const _trigger = 56.0;

  /// 气泡最多跟出去多远。
  static const _reach = 64.0;

  /// 气泡离原处多远。松手后弹回来。
  late final _shift = AnimationController.unbounded(vsync: this);
  double _pulled = 0;

  @override
  void dispose() {
    _shift.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails details) {
    final before = _pulled;
    _pulled += details.delta.dx;
    if (before <= _trigger && _pulled > _trigger) HapticFeedback.selectionClick();
    _shift.value = math.min(_reach, math.pow(math.max(0, _pulled), 0.9).toDouble());
  }

  void _end({required bool reply}) {
    final due = reply && _pulled > _trigger;
    _pulled = 0;
    if (Motion.reduced(context)) {
      _shift.value = 0;
    } else {
      _shift.animateTo(0, duration: Motion.enter, curve: Motion.enterCurve);
    }
    if (due) widget.onReply?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onReply == null) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: (_) => _end(reply: true),
      onHorizontalDragCancel: () => _end(reply: false),
      child: AnimatedBuilder(
        animation: _shift,
        builder: (context, child) {
          final shown = (_shift.value / 48).clamp(0.0, 1.0);
          return Stack(
            clipBehavior: Clip.none,
            children: [
              if (shown > 0)
                PositionedDirectional(
                  start: Gap.xs,
                  top: 0,
                  bottom: 0,
                  child: Opacity(
                    opacity: shown,
                    child: Transform.scale(
                      scale: 0.7 + 0.3 * shown,
                      child: Icon(Icons.reply_rounded, size: 20, color: context.colors.textSecondary),
                    ),
                  ),
                ),
              Transform.translate(offset: Offset(_shift.value, 0), child: child),
            ],
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// 新来的一条：用户的从输入条那里升上来，Remi 的原地淡入。[animate] 为假的（打开时已经在的）直接显示。
class BubbleAppear extends StatefulWidget {
  const BubbleAppear({super.key, required this.mine, required this.animate, required this.child});

  final bool mine;

  /// 只认第一次给的。
  final bool animate;
  final Widget child;

  @override
  State<BubbleAppear> createState() => _BubbleAppearState();
}

class _BubbleAppearState extends State<BubbleAppear> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.page, value: widget.animate ? 0 : 1);
  late final _curve = CurvedAnimation(parent: _controller, curve: Motion.pageCurve);

  @override
  void initState() {
    super.initState();
    if (widget.animate) _controller.forward();
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rise = widget.mine && !Motion.reduced(context) ? 54.0 : 0.0;
    final from = widget.mine ? 0.2 : 0.0;
    return AnimatedBuilder(
      animation: _curve,
      builder: (context, child) => Opacity(
        opacity: from + (1 - from) * _curve.value,
        child: Transform.translate(offset: Offset(0, rise * (1 - _curve.value)), child: child),
      ),
      child: widget.child,
    );
  }
}
