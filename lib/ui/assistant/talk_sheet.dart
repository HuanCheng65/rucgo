import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/page.dart' show barHeight;
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';

/// 对话这一层停在哪。
enum TalkRest {
  /// 只露出输入条。
  min,

  /// 露出最后几句。
  low,

  /// 拉到顶栏下面，整段都看得到。
  full,
}

/// 结果在下面一层、对话浮在它上面，两者一页：对话从底部露出一截，可以拉上来、按下去。
///
/// 对话一直按拉到最高时的大小排，露出多少只是裁掉上面：拖的时候字不动，也不重排。还没有结果
/// （[result] 为空）时对话占满整页。
class TalkSheet extends StatefulWidget {
  const TalkSheet({
    super.key,
    required this.result,
    required this.talk,
    required this.rest,
    required this.onRest,
    required this.low,
    required this.min,
  });

  /// 把手那一条有多高。
  static const handleHeight = 32.0;

  final Widget? result;
  final Widget talk;
  final TalkRest rest;
  final ValueChanged<TalkRest> onRest;

  /// 停在 [TalkRest.low]、[TalkRest.min] 时多高，键盘顶上来的那一截不算。
  final double low;
  final double min;

  /// 键盘比手势条多占多少。
  static double liftOf(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    return keyboard > 0 ? math.max(0, math.max(keyboard, media.viewPadding.bottom) - media.padding.bottom) : 0;
  }

  /// 拉到最高时，对话的上沿在哪。
  static double topOf(BuildContext context) => MediaQuery.paddingOf(context).top + barHeight + Gap.s;

  @override
  State<TalkSheet> createState() => _TalkSheetState();
}

class _TalkSheetState extends State<TalkSheet> with SingleTickerProviderStateMixin {
  /// 此刻多高，键盘的那一截不算。
  late final _height = AnimationController.unbounded(vsync: this);

  bool _dragging = false;
  double _full = 0;

  double get _target => switch (widget.rest) {
        TalkRest.min => widget.min,
        TalkRest.low => widget.low,
        TalkRest.full => _full,
      };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final before = _full;
    _full = MediaQuery.sizeOf(context).height - TalkSheet.topOf(context);
    if (before == 0 || before != _full && !_dragging) _height.value = _target;
  }

  @override
  void didUpdateWidget(TalkSheet old) {
    super.didUpdateWidget(old);
    if (widget.result == null) return;
    if (old.result == null) {
      // 对话原来占满整页：从顶栏下面落下来，露出结果。
      _height.value = _full;
      _go();
    } else if (!_dragging && widget.rest != old.rest) {
      _go();
    } else if (!_dragging && (widget.low != old.low || widget.min != old.min)) {
      final moved = (_target - _height.value).abs();
      // 里面一点点长高时贴着它走，一下子换了一段才要过程。
      _height.isAnimating || moved > 40 ? _go() : _height.value = _target;
    }
  }

  void _go() {
    if (Motion.reduced(context)) {
      _height.value = _target;
    } else {
      _height.animateTo(_target, duration: Motion.page, curve: Motion.pageCurve);
    }
  }

  void _start(DragStartDetails _) {
    _dragging = true;
    _height.stop();
  }

  void _drag(DragUpdateDetails d) =>
      _height.value = (_height.value - d.delta.dy).clamp(math.min(widget.min, _full), _full);

  void _end(double speed) {
    _dragging = false;
    final at = _height.value;
    final stops = {TalkRest.min: widget.min, TalkRest.low: widget.low, TalkRest.full: _full};
    final TalkRest to;
    if (speed.abs() > 300) {
      // 甩出去的，到那个方向的下一档。
      to = speed < 0
          ? stops.entries.firstWhere((e) => e.value > at, orElse: () => stops.entries.last).key
          : stops.entries.lastWhere((e) => e.value < at, orElse: () => stops.entries.first).key;
    } else {
      to = stops.entries.reduce((a, b) => (a.value - at).abs() <= (b.value - at).abs() ? a : b).key;
    }
    if (to == widget.rest) {
      _go();
    } else {
      widget.onRest(to);
    }
  }

  @override
  void dispose() {
    _height.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = L10n.of(context);
    final size = MediaQuery.sizeOf(context);
    final lift = TalkSheet.liftOf(context);
    final whole = widget.result == null;
    final up = widget.rest == TalkRest.full;
    return ColoredBox(
      color: c.background,
      child: Stack(
        children: [
          if (widget.result case final result?) Positioned.fill(
              key: const ValueKey('result'),
              // 换一份看时淡过去。
              child: AnimatedSwitcher(duration: Motion.of(context, Motion.enter), child: result),
            ),
          AnimatedBuilder(
            key: const ValueKey('talk'),
            animation: _height,
            builder: (context, child) {
              final height = whole ? size.height : math.min(_full, _height.value + lift);
              final radius = whole ? BorderRadius.zero : const BorderRadius.vertical(top: Radius.circular(Radii.sheet));
              return Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: height,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    boxShadow: whole
                        ? null
                        : [
                            BoxShadow(color: c.border, spreadRadius: 0.5),
                            const BoxShadow(color: Color(0x17000000), blurRadius: 32, offset: Offset(0, -10)),
                          ],
                  ),
                  child: ClipRRect(borderRadius: radius, child: child),
                ),
              );
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: OverflowBox(
                    alignment: Alignment.bottomCenter,
                    minHeight: whole ? size.height : _full,
                    maxHeight: whole ? size.height : _full,
                    child: widget.talk,
                  ),
                ),
                if (!whole)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: TalkSheet.handleHeight,
                    child: Semantics(
                      button: true,
                      label: up ? l10n.jobTalkCollapse : l10n.jobTalkExpand,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => widget.onRest(up ? TalkRest.low : TalkRest.full),
                        onVerticalDragStart: _start,
                        onVerticalDragUpdate: _drag,
                        onVerticalDragEnd: (d) => _end(d.primaryVelocity ?? 0),
                        onVerticalDragCancel: () => _dragging ? _end(0) : null,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [c.background, c.background, c.background.withValues(alpha: 0)],
                              stops: const [0, 0.6, 1],
                            ),
                          ),
                          child: Center(
                            child: Container(
                              width: 36,
                              height: 5,
                              decoration: ShapeDecoration(
                                color: c.textTertiary.withValues(alpha: 0.45),
                                shape: const StadiumBorder(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
