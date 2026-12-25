/// 单独办的事列出的清单：做完的打勾，正在做的那一项下面是它的几步，没做的浅色。
library;

import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'fold_row.dart';
import 'step_lines.dart';

/// 正在办时整张清单都在；办完以后收成 [summary] 一行，点开是整张清单与每一项的几步。
class WorkList extends StatefulWidget {
  const WorkList(this.parts, {super.key, this.thinking, this.summary, this.stopped = false, this.onOpen});

  final List<WorkPart> parts;

  /// 两步之间，正在想：接在正在做的那一项末尾，没有这样一项时放在清单下面。
  final StepLine? thinking;

  /// 办完了：共几步、用了多久。正在办的为空。
  final String? summary;

  /// 停在半路、还没接着办：清单先展开着，看得到做到哪一项。
  final bool stopped;

  /// 点开了收着的过程。
  final VoidCallback? onOpen;

  @override
  State<WorkList> createState() => _WorkListState();
}

class _WorkListState extends State<WorkList> {
  /// 用户点过的照用户的。
  bool? _open;

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final running = summary == null;
    final open = _open ?? widget.stopped;
    final loose = running && !widget.parts.any((p) => p.step.active) ? widget.thinking : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucExpand(
          open: !running,
          builder: (context) => FoldRow(label: summary ?? '', open: open, onTap: () {
            setState(() => _open = !open);
            if (!open) widget.onOpen?.call();
          }),
        ),
        // 办完的那一刻从整张清单收成上面一行，不是换成另一块。
        RucExpand(
          open: running || open,
          builder: (context) => Padding(
            // 与下面的结果隔开。
            padding: EdgeInsets.only(bottom: running ? 0 : Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, part) in widget.parts.indexed)
                  _Item(
                    key: ValueKey(i),
                    part: running && part.step.active && widget.thinking != null
                        ? (step: part.step, lines: [...part.lines, widget.thinking!])
                        : part,
                    running: running,
                    // 收起途中不展开各项。
                    all: !running && open && !widget.stopped,
                  ),
                RucExpand(
                  open: loose != null,
                  builder: (context) => Padding(
                    padding: const EdgeInsetsDirectional.only(start: _textStart),
                    child: loose == null ? const SizedBox.shrink() : _Line(loose),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

const _mark = 20.0;

/// 文字从哪里开始。
const _textStart = _mark + Gap.m;

class _Item extends StatefulWidget {
  const _Item({super.key, required this.part, required this.running, required this.all});

  final WorkPart part;

  /// 这件事还在办。
  final bool running;

  /// 办完以后看过程：每一项都展开。
  final bool all;

  @override
  State<_Item> createState() => _ItemState();
}

class _ItemState extends State<_Item> {
  /// 用户点过的照用户的；没点过时，办完以后都展开，正在办、停在半路时只展开正在做的那一项。
  bool? _open;

  /// 正在做的那一项留着最近几步，更早的收成一行。
  static const _recent = 3;
  bool _earlier = false;

  /// 打开页面时已经有的几步不做动画。
  bool _built = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _built = true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (:step, :lines) = widget.part;
    final active = widget.running && step.active;
    final foldable = !active && lines.isNotEmpty;
    final open = active || (_open ?? (step.active || widget.all));
    // 用户点开的、办完以后看的都列全；做完时自己收起的照原来的样子收。
    final hidden = _open != true && !widget.all && lines.length > _recent + 1 ? lines.length - _recent : 0;
    final color = active
        ? c.textPrimary
        : step.done || lines.isNotEmpty
            ? c.textSecondary
            : c.textTertiary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: foldable,
          expanded: foldable ? open : null,
          checked: step.done,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: foldable ? () => setState(() => _open = !open) : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      // 与文字的第一行居中，字号放大时也是。
                      height: MediaQuery.textScalerOf(context).scale(16) * 24 / 16,
                      child: Center(
                        child: RucSwitcher(
                          fast: true,
                          scale: true,
                          alignment: Alignment.center,
                          child: step.done
                              ? Icon(Icons.check_rounded, key: const ValueKey('done'), size: _mark, color: c.textSecondary)
                              : _Ring(key: ValueKey(active), turning: active),
                        ),
                      ),
                    ),
                    const SizedBox(width: Gap.m),
                    Expanded(
                      child: Text(
                        step.text,
                        style: context.type.rowTitle.copyWith(
                          fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                          fontSize: 16,
                          height: 24 / 16,
                          color: color,
                        ),
                      ),
                    ),
                    if (foldable)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: Gap.s, top: Gap.xs),
                        child: AnimatedRotation(
                          turns: open ? 0.25 : 0,
                          duration: Motion.of(context, Motion.enter),
                          curve: Motion.enterCurve,
                          child: Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        RucExpand(
          open: open && lines.isNotEmpty,
          builder: (context) => Padding(
            padding: const EdgeInsetsDirectional.only(start: _textStart, bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RucExpand(
                  open: hidden > 0,
                  builder: (context) => FoldRow(
                    label: L10n.of(context).jobEarlierSteps(lines.take(hidden).fold(0, (n, s) => n + s.count)),
                    open: _earlier,
                    small: true,
                    onTap: () => setState(() => _earlier = !_earlier),
                  ),
                ),
                for (final (i, line) in lines.indexed)
                  _Slot(key: ValueKey(i), shown: _earlier || i >= hidden, animate: _built, child: _Line(line)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 一步占的位置：出现时从零长高，收起时缩回去。新的一步与被它顶掉的那一步用同一条曲线，加起来一直是
/// 一行高，下面的几项不动。
class _Slot extends StatelessWidget {
  const _Slot({super.key, required this.shown, required this.animate, required this.child});

  final bool shown;

  /// 第一次出现要不要动画。
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: animate || !shown ? 0 : 1, end: shown ? 1 : 0),
        duration: Motion.of(context, Motion.enter),
        curve: Motion.enterCurve,
        builder: (context, v, child) => v == 0
            ? const SizedBox(width: double.infinity)
            : ClipRect(
                child: Align(
                  alignment: AlignmentDirectional.bottomStart,
                  heightFactor: v,
                  child: v == 1 ? child : Opacity(opacity: v, child: child),
                ),
              ),
        child: child,
      );
}

/// 一项里的一步，只占一行；没通过核对的下面写原因。
class _Line extends StatelessWidget {
  const _Line(this.line);

  final StepLine line;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.label.copyWith(fontWeight: FontWeight.w400, height: 21 / 14, color: c.textSecondary);
    // 撑满整行：展开时外面放宽了宽度，不撑满就排到中间去了。
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (line.live)
            RucShimmerText(line.text, style: style, base: c.textTertiary, highlight: c.textPrimary)
          else
            Text(line.text, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (line.denied case final note?) Text(note, style: style.copyWith(color: c.warning)),
        ],
      ),
    );
  }
}

/// 还没做完的一项前面的圆圈；正在做的有一段在转。
class _Ring extends StatefulWidget {
  const _Ring({super.key, required this.turning});

  final bool turning;

  @override
  State<_Ring> createState() => _RingState();
}

class _RingState extends State<_Ring> with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.turning && !Motion.reduced(context)) {
      if (!_turn.isAnimating) _turn.repeat();
    } else {
      _turn.stop();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (!widget.turning) {
      return Container(
        width: _mark,
        height: _mark,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: c.textTertiary.withValues(alpha: 0.7), width: 1.5),
        ),
      );
    }
    return RotationTransition(
      turns: _turn,
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: SizedBox.square(
          dimension: _mark - 2,
          child: CircularProgressIndicator(
            value: 0.25,
            strokeWidth: 2,
            color: c.textPrimary,
            backgroundColor: c.textTertiary.withValues(alpha: 0.32),
          ),
        ),
      ),
    );
  }
}
