/// 单独办的事列出的清单：做完的打勾，正在做的那一项下面是它的几步，没做的浅色。
library;

import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'chat/chat_motion.dart' show ChatAppear;
import 'fold_row.dart';
import 'step_lines.dart';

/// 正在办时整张清单都在；办完以后收成 [summary] 一行，点开是整张清单与每一项的几步。
class WorkList extends StatefulWidget {
  const WorkList(this.parts, {super.key, this.thinking, this.summary, this.stopped = false});

  final List<WorkPart> parts;

  /// 两步之间，正在想：接在正在做的那一项末尾，没有这样一项时放在清单下面。
  final StepLine? thinking;

  /// 办完了：共几步、用了多久。正在办的为空。
  final String? summary;

  /// 停在半路、还没接着办：清单先展开着，看得到做到哪一项。
  final bool stopped;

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
    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, part) in widget.parts.indexed)
          _Item(
            key: ValueKey(i),
            part: running && part.step.active && widget.thinking != null
                ? (step: part.step, lines: [...part.lines, widget.thinking!])
                : part,
            running: running,
            stopped: widget.stopped,
          ),
        RucExpand(
          open: loose != null,
          builder: (context) => Padding(
            padding: const EdgeInsetsDirectional.only(start: _textStart),
            child: loose == null ? const SizedBox.shrink() : _Line(loose),
          ),
        ),
      ],
    );
    if (running) return list;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FoldRow(label: summary, open: open, onTap: () => setState(() => _open = !open)),
        RucExpand(
          open: open,
          // 与下面的结果隔开。
          builder: (context) => Padding(padding: const EdgeInsets.only(bottom: Gap.m), child: list),
        ),
      ],
    );
  }
}

const _mark = 20.0;

/// 文字从哪里开始。
const _textStart = _mark + Gap.m;

class _Item extends StatefulWidget {
  const _Item({super.key, required this.part, required this.running, required this.stopped});

  final WorkPart part;

  /// 这件事还在办。
  final bool running;

  /// 停在半路。
  final bool stopped;

  @override
  State<_Item> createState() => _ItemState();
}

class _ItemState extends State<_Item> {
  /// 用户点过的照用户的；没点过时，办完以后都展开，正在办、停在半路时只展开正在做的那一项。
  bool? _open;

  /// 正在做的那一项留着最近几步，更早的收成一行。
  static const _recent = 3;
  bool _earlier = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (:step, :lines) = widget.part;
    final active = widget.running && step.active;
    final foldable = !active && lines.isNotEmpty;
    final unfinished = widget.running || widget.stopped;
    final open = active || (_open ?? (step.active || !unfinished));
    final hidden = unfinished && step.active ? (lines.length - _recent).clamp(0, lines.length) : 0;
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
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: RucSwitcher(
                        fast: true,
                        scale: true,
                        alignment: Alignment.center,
                        child: step.done
                            ? Icon(Icons.check_rounded, key: const ValueKey('done'), size: _mark, color: c.textSecondary)
                            : _Ring(key: ValueKey(active), turning: active),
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
                  RucExpand(
                    key: ValueKey(i),
                    open: _earlier || i >= hidden,
                    builder: (context) => active ? ChatAppear(child: _Line(line)) : _Line(line),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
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
