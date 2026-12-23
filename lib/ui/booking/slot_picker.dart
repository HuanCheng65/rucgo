import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';
import 'room_timeline.dart';

/// 选时段时怎么取整、最短最长多久。
///
/// 一笔预约只有一个开始、一个结束（`saveReservation` 的 `begin` 与 `end`，学校网页也只能
/// 选一段），所以选中的永远是某一段可约时间里连续的一截。各个方法都夹在那一段和时长
/// 上下限以内，不会给出约不了的结果。
class SlotRules {
  SlotRules(BookPolicy policy, this.step)
      : min = _ceil(policy.minDuration, step),
        max = _max(_floor(policy.maxDuration, step), _ceil(policy.minDuration, step));

  final Duration step;
  final Duration min;
  final Duration max;

  /// 点一下先给多长，再由人去改。
  static const _initial = Duration(hours: 1);

  static Duration _ceil(Duration d, Duration step) => step * math.max(1, (d.inMinutes / step.inMinutes).ceil());
  static Duration _floor(Duration d, Duration step) => step * (d.inMinutes ~/ step.inMinutes);
  static Duration _max(Duration a, Duration b) => a > b ? a : b;
  static Duration _min(Duration a, Duration b) => a < b ? a : b;
  static Duration _clamp(Duration v, Duration low, Duration high) => _max(low, _min(high, v));

  /// 在 [block] 里点了 [at]：从那一格起，先选一小时。整段都不够最短时长时把整段给出去，
  /// 由页面说明单次不得少于多久。
  TimeRange pick(TimeRange block, Duration at) {
    final length = block.to - block.from;
    if (length < min) return block;
    final slot = block.from + step * ((at - block.from).inMinutes / step.inMinutes).floor();
    final from = _clamp(slot, block.from, block.to - min);
    return (from: from, to: _min(block.to, from + _clamp(_initial, min, max)));
  }

  /// 把开始移到 [from]，结束不动。
  TimeRange dragStart(TimeRange block, TimeRange now, Duration from) {
    if (block.to - block.from < min) return now;
    return (from: _clamp(from, _max(block.from, now.to - max), now.to - min), to: now.to);
  }

  /// 把结束移到 [to]，开始不动。
  TimeRange dragEnd(TimeRange block, TimeRange now, Duration to) {
    if (block.to - block.from < min) return now;
    return (from: now.from, to: _clamp(to, now.from + min, _min(block.to, now.from + max)));
  }

  /// 整段挪到从 [from] 开始，长短不变。
  TimeRange move(TimeRange block, TimeRange now, Duration from) {
    final length = now.to - now.from;
    final start = _clamp(from, block.from, block.to - length);
    return (from: start, to: start + length);
  }

  /// 按加减键改开始：结束跟着走，碰到这一段的末尾才变短。
  TimeRange stepStart(TimeRange block, TimeRange now, int by) {
    if (block.to - block.from < min) return now;
    final from = _clamp(now.from + step * by, block.from, block.to - min);
    return (from: from, to: _min(block.to, from + (now.to - now.from)));
  }

  /// 把 [d] 收到整格。
  Duration snap(Duration d) => step * (d.inMicroseconds / step.inMicroseconds).round();
}

/// 在时间轴上选一段时间。
///
/// 点一段可约的，时间轴放大到这一段，选中的一截盖成深色：拖两端改长短，拖中间整体挪动，
/// 下面的加减键一格一格地调。一天二十几格挤在一屏宽里，手指点不准，放大以后每格有
/// 二三十点宽。右上角「查看全天」或点空白处回到全天，选中的不丢。
class SlotPicker extends StatefulWidget {
  const SlotPicker({
    super.key,
    required this.day,
    required this.policy,
    required this.selection,
    required this.onChanged,
    this.now,
  });

  final DayAvailability day;
  final BookPolicy policy;
  final TimeRange? selection;
  final ValueChanged<TimeRange> onChanged;

  /// 现在几点，决定今天的时间轴从哪里画起。只有测试给。
  final DateTime? now;

  @override
  State<SlotPicker> createState() => _SlotPickerState();
}

enum _Grip { start, end, whole }

class _SlotPickerState extends State<SlotPicker> {
  static const _height = 44.0;

  /// 手指离块或离两端多远以内都算点中。
  static const _slop = 22.0;

  late final SlotRules _rules = SlotRules(widget.policy, widget.day.slice);
  late final List<TimeRange> _free = freeIntervals(widget.day);
  late final TimeRange _wholeDay = timelineWindow([widget.day], widget.now ?? DateTime.now());

  bool _zoomed = false;

  /// 正在拖的是哪一头，以及按下时的位置与选区。
  ({_Grip grip, double x, TimeRange range})? _drag;

  TimeRange? get _block {
    final s = widget.selection;
    if (s == null) return null;
    return _free.where((b) => b.from <= s.from && b.to >= s.to).firstOrNull;
  }

  TimeRange get _window {
    final block = _block;
    return _zoomed && block != null ? _zoomTo(block) : _wholeDay;
  }

  /// 放大到 [block]，两边各留半小时，看得出前后接着什么；至少四小时宽。
  TimeRange _zoomTo(TimeRange block) {
    const half = Duration(minutes: 30);
    final whole = _wholeDay.to - _wholeDay.from;
    var span = block.to - block.from + half * 2;
    if (span < const Duration(hours: 4)) span = const Duration(hours: 4);
    if (span >= whole) return _wholeDay;
    final centre = (block.from + block.to) ~/ 2 - span ~/ 2;
    // 起点收到半点，刻度才落在整齐的位置上。
    var from = half * (centre.inMinutes / 30).floor();
    if (from > _wholeDay.to - span) from = _wholeDay.to - span;
    if (from < _wholeDay.from) from = _wholeDay.from;
    return (from: from, to: from + span);
  }

  void _change(TimeRange next) {
    if (next == widget.selection) return;
    HapticFeedback.selectionClick();
    widget.onChanged(next);
  }

  void _tap(double dx, double width) {
    final window = _window;
    double x(Duration at) => positionIn(window, at) * width;
    final chosen = widget.selection;
    if (chosen != null && dx >= x(chosen.from) && dx <= x(chosen.to)) {
      setState(() => _zoomed = true);
      return;
    }
    // 半小时的块只有十来点宽，点在旁边一点也算它。
    double away(TimeRange b) => math.max(0, math.max(x(b.from) - dx, dx - x(b.to)));
    final nearest = _free.reduce((a, b) => away(b) < away(a) ? b : a);
    if (away(nearest) > _slop) {
      setState(() => _zoomed = false);
      return;
    }
    final at = window.from + (window.to - window.from) * (dx / width);
    setState(() => _zoomed = true);
    _change(_rules.pick(nearest, at));
  }

  void _dragDown(double dx, double width) {
    final s = widget.selection;
    if (s == null || _block == null) return;
    final left = positionIn(_window, s.from) * width, right = positionIn(_window, s.to) * width;
    if (dx < left - _slop || dx > right + _slop) return;
    final edge = math.min(_slop, (right - left) / 3);
    final grip = dx < left + edge
        ? _Grip.start
        : dx > right - edge
            ? _Grip.end
            : _Grip.whole;
    _drag = (grip: grip, x: dx, range: s);
  }

  void _dragTo(double dx, double width) {
    final drag = _drag, block = _block, s = widget.selection;
    if (drag == null || block == null || s == null) return;
    final by = _rules.snap((_window.to - _window.from) * ((dx - drag.x) / width));
    final from = drag.range;
    _change(switch (drag.grip) {
      _Grip.start => _rules.dragStart(block, from, from.from + by),
      _Grip.end => _rules.dragEnd(block, from, from.to + by),
      _Grip.whole => _rules.move(block, from, from.from + by),
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final window = _window;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 按钮出不出现，这一行都一样高。
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Expanded(child: Text(l10n.bookingSelectSlot, style: t.heading)),
              if (window != _wholeDay)
                Transform.translate(
                  // 按钮自带左右留白，字要与卡片内容右缘对齐。
                  offset: const Offset(Gap.m, 0),
                  child: RucTextButton(
                    label: l10n.bookingWholeDay,
                    onPressed: () => setState(() => _zoomed = false),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: Gap.s),
        if (_free.isEmpty)
          const FullyBookedLine(height: _height)
        else ...[
          Semantics(
            label: l10n.bookingFreeRanges(intervalsText(_free)),
            excludeSemantics: true,
            child: LayoutBuilder(builder: (context, box) => _timeline(context, window, box.maxWidth)),
          ),
          const SizedBox(height: Gap.m),
          _editor(context),
        ],
      ],
    );
  }

  Widget _timeline(BuildContext context, TimeRange window, double width) {
    final style = BlockLabelStyle.of(context);
    final block = _block;
    // 时刻按落定后的样子排好，动画途中跟着块走，不逐帧重排。
    final labels = <TimeRange, BlockLabel>{};
    if (window == _wholeDay) {
      final placed = placeLabels(_free, window, width, _height, style);
      if (placed != null) labels.addAll(Map.fromIterables(_free, placed));
    } else {
      for (final b in _free) {
        // 放大以后只写完整看得见、写得进块里的。
        if (b.from < window.from || b.to > window.to) continue;
        final placed = placeLabels([b], window, width, _height, style)?.single;
        if (placed != null && placed.inside) labels[b] = placed;
      }
    }
    // 选中的那一段由下面的开始、结束来说。
    labels.remove(block);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) => _tap(d.localPosition.dx, width),
      onHorizontalDragDown: (d) => _dragDown(d.localPosition.dx, width),
      onHorizontalDragStart: (_) => setState(() {}),
      onHorizontalDragUpdate: (d) => _dragTo(d.localPosition.dx, width),
      onHorizontalDragEnd: (_) => setState(() => _drag = null),
      onHorizontalDragCancel: () => _drag = null,
      child: TweenAnimationBuilder<_View>(
        tween: _ViewTween(end: _View.of(window, widget.selection)),
        duration: _drag == null ? Motion.of(context, Motion.enter) : Duration.zero,
        curve: Motion.enterCurve,
        builder: (context, view, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRect(
              child: SizedBox(
                height: _height,
                child: Stack(
                  children: [
                    const Positioned(left: 0, right: 0, top: _height / 2 - 1, child: TimelineTrack()),
                    for (final b in _free) ...[
                      Positioned(
                        left: view.x(b.from, width),
                        width: view.x(b.to, width) - view.x(b.from, width),
                        top: 0,
                        bottom: 0,
                        child: FreeBlock(label: labels[b], style: style),
                      ),
                      if (labels[b] case final label? when !label.inside)
                        Positioned(
                          left: label.after ? view.x(b.to, width) : view.x(b.from, width) - label.width,
                          width: label.width,
                          top: 0,
                          bottom: 0,
                          child: OutsideLabel(label: label, style: style),
                        ),
                    ],
                    if (view.selected case (final from, final to))
                      Positioned(
                        left: view.at(from, width),
                        width: view.at(to, width) - view.at(from, width),
                        top: 0,
                        bottom: 0,
                        child: const _Pill(),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: Gap.s),
            TimelineScale(window: view.window),
          ],
        ),
      ),
    );
  }

  /// 没选时一句提示，选了以后是开始与结束。两种状态等高，下面的表单不跳动。
  Widget _editor(BuildContext context) {
    final l10n = L10n.of(context);
    final s = widget.selection, block = _block;
    final chosen = s != null && block != null;
    final shown = s ?? _free.first;
    final within = block ?? _free.first;

    void apply(TimeRange next) {
      setState(() => _zoomed = true);
      _change(next);
    }

    // 点了没有变化的键就是到头了，按灰。
    VoidCallback? to(TimeRange next) => next == shown ? null : () => apply(next);
    final editor = Row(
      children: [
        Expanded(
          child: _Stepper(
            label: l10n.bookingStart,
            value: shown.from,
            step: _rules.step,
            onEarlier: to(_rules.stepStart(within, shown, -1)),
            onLater: to(_rules.stepStart(within, shown, 1)),
          ),
        ),
        const SizedBox(width: Gap.m - 2),
        Expanded(
          child: _Stepper(
            label: l10n.bookingEnd,
            value: shown.to,
            step: _rules.step,
            onEarlier: to(_rules.dragEnd(within, shown, shown.to - _rules.step)),
            onLater: to(_rules.dragEnd(within, shown, shown.to + _rules.step)),
          ),
        ),
      ],
    );
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        Visibility.maintain(visible: chosen, child: ExcludeFocus(excluding: !chosen, child: editor)),
        if (!chosen) Text(l10n.bookingPickHint, style: context.type.body),
      ],
    );
  }
}

/// 选中的一截。两端各一道短竖线，表示能拖。
class _Pill extends StatelessWidget {
  const _Pill();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: ShapeDecoration(color: c.onAvailable, shape: rucShape(Radii.inner)),
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 16) return const SizedBox.shrink();
        final grip = Container(
          width: 3,
          height: 16,
          decoration: ShapeDecoration(color: c.available, shape: const StadiumBorder()),
        );
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: box.maxWidth < 40 ? 3 : 7),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [grip, grip]),
        );
      }),
    );
  }
}

/// 「开始」「结束」各一个：中间时刻，两边减加。
class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.value,
    required this.step,
    required this.onEarlier,
    required this.onLater,
  });

  final String label;
  final Duration value;
  final Duration step;
  final VoidCallback? onEarlier;
  final VoidCallback? onLater;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    Widget key(IconData icon, String tooltip, VoidCallback? onPressed) => SizedBox(
          width: 44,
          height: 48,
          child: IconButton(
            onPressed: onPressed,
            tooltip: '$label，$tooltip',
            iconSize: 18,
            color: c.textPrimary,
            disabledColor: c.textTertiary.withValues(alpha: 0.4),
            icon: Icon(icon),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: t.rowMeta),
        const SizedBox(height: Gap.xs + 2),
        Material(
          color: c.background,
          shape: rucShape(Radii.control),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              key(Icons.remove_rounded, l10n.bookingEarlier(step.inMinutes), onEarlier),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(clockText(value), style: t.figureM.copyWith(fontSize: 17)),
                ),
              ),
              key(Icons.add_rounded, l10n.bookingLater(step.inMinutes), onLater),
            ],
          ),
        ),
      ],
    );
  }
}

/// 动画的一帧：时间轴的两端与选中的两端，单位分钟。
class _View {
  const _View(this.from, this.to, this.selected);

  factory _View.of(TimeRange window, TimeRange? selection) => _View(
        window.from.inMinutes.toDouble(),
        window.to.inMinutes.toDouble(),
        selection == null
            ? null
            : (selection.from.inMinutes.toDouble(), selection.to.inMinutes.toDouble()),
      );

  final double from;
  final double to;
  final (double, double)? selected;

  double at(double minutes, double width) => (minutes - from) / (to - from) * width;
  double x(Duration time, double width) => at(time.inMinutes.toDouble(), width);

  TimeRange get window => (from: _duration(from), to: _duration(to));
  static Duration _duration(double minutes) =>
      Duration(microseconds: (minutes * Duration.microsecondsPerMinute).round());

  @override
  bool operator ==(Object other) =>
      other is _View && other.from == from && other.to == to && other.selected == selected;

  @override
  int get hashCode => Object.hash(from, to, selected);
}

class _ViewTween extends Tween<_View> {
  _ViewTween({super.end});

  @override
  _View lerp(double t) {
    final a = begin!, b = end!;
    // 从没有到有：直接出现在那一段上，跟着时间轴一起放大。
    final target = b.selected, start = a.selected ?? target;
    return _View(
      lerpDouble(a.from, b.from, t)!,
      lerpDouble(a.to, b.to, t)!,
      target == null || start == null
          ? null
          : (lerpDouble(start.$1, target.$1, t)!, lerpDouble(start.$2, target.$2, t)!),
    );
  }
}
