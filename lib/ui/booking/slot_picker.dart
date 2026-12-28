import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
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

  /// 拖动途中手指所在的那一段，不收到整格：深色块跟着手指走，松手才滑到选中的那几格上。
  final _finger = ValueNotifier<TimeRange?>(null);

  /// 写在块外面的时刻，最近一次的样子：放大以后淡掉，淡的时候还跟着块走。
  final _outside = <TimeRange, BlockLabel>{};

  /// 最近一次放大时刻度隔多久标一个。
  Duration? _zoomedStep;

  @override
  void dispose() {
    _finger.dispose();
    super.dispose();
  }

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
    final from = drag.range;
    TimeRange after(Duration by) => switch (drag.grip) {
          _Grip.start => _rules.dragStart(block, from, from.from + by),
          _Grip.end => _rules.dragEnd(block, from, from.to + by),
          _Grip.whole => _rules.move(block, from, from.from + by),
        };
    final by = (_window.to - _window.from) * ((dx - drag.x) / width);
    _finger.value = after(by);
    _change(after(_rules.snap(by)));
  }

  /// 松手：从手指停下的地方滑到选中的那几格上。
  void _dragEnd() {
    _drag = null;
    _finger.value = null;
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
              Transform.translate(
                // 按钮自带左右留白，字要与卡片内容右缘对齐。
                offset: const Offset(Gap.m, 0),
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.centerRight,
                  child: window == _wholeDay
                      ? const SizedBox.shrink(key: ValueKey(false))
                      : KeyedSubtree(
                          key: const ValueKey(true),
                          child: RucTextButton(
                            label: l10n.bookingWholeDay,
                            onPressed: () => setState(() => _zoomed = false),
                          ),
                        ),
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
    for (final MapEntry(key: b, value: label) in labels.entries) {
      if (!label.inside) _outside[b] = label;
    }

    // 全天与放大以后的刻度疏密不同：两排都跟着时间轴走，一排淡出、一排淡入，不在途中跳出
    // 几个来。
    final zoomed = window != _wholeDay;
    final wholeStep = TimelineScale.stepFor(_wholeDay);
    if (zoomed) _zoomedStep = TimelineScale.stepFor(window);
    final steps = {wholeStep, ?_zoomedStep};
    final step = zoomed ? _zoomedStep : wholeStep;

    Widget shown(bool on, Widget child) => AnimatedOpacity(
          opacity: on ? 1 : 0,
          duration: Motion.press,
          curve: Motion.pressCurve,
          child: child,
        );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) => _tap(d.localPosition.dx, width),
      onHorizontalDragDown: (d) => _dragDown(d.localPosition.dx, width),
      onHorizontalDragUpdate: (d) => _dragTo(d.localPosition.dx, width),
      onHorizontalDragEnd: (_) => _dragEnd(),
      onHorizontalDragCancel: _dragEnd,
      child: TweenAnimationBuilder<_View>(
        tween: _ViewTween(end: _View.of(window)),
        duration: Motion.of(context, Motion.enter),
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
                        child: FreeBlock(label: labels[b], style: style, live: true),
                      ),
                      if (_outside[b] case final label?)
                        Positioned(
                          left: label.after ? view.x(b.to, width) : view.x(b.from, width) - label.width,
                          width: label.width,
                          top: 0,
                          bottom: 0,
                          child: shown(labels[b] == label, OutsideLabel(label: label, style: style)),
                        ),
                    ],
                    if (widget.selection case final selection?) _selected(selection, view, width),
                  ],
                ),
              ),
            ),
            const SizedBox(height: Gap.s),
            Stack(
              children: [
                for (final s in steps) shown(s == step, TimelineScale(window: view.window, step: s)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 选中的一截。拖着的时候就在手指底下，不经过动画；其余时候滑到新的位置上。第一次出现
  /// 直接在那一段上淡入，跟着时间轴一起放大。
  Widget _selected(TimeRange selection, _View view, double width) => ValueListenableBuilder(
        valueListenable: _finger,
        builder: (context, finger, pill) => TweenAnimationBuilder<_Span>(
          tween: _SpanTween(end: _span(finger ?? selection)),
          duration: finger == null ? Motion.of(context, Motion.enter) : Duration.zero,
          curve: Motion.enterCurve,
          builder: (context, span, pill) => Positioned(
            left: view.at(span.$1, width),
            width: view.at(span.$2, width) - view.at(span.$1, width),
            top: 0,
            bottom: 0,
            child: pill!,
          ),
          child: pill,
        ),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: Motion.press,
          curve: Motion.pressCurve,
          builder: (context, t, pill) => Opacity(opacity: t, child: pill),
          child: const _Pill(),
        ),
      );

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
        IgnorePointer(
          ignoring: !chosen,
          child: ExcludeFocus(
            excluding: !chosen,
            child: AnimatedOpacity(
              opacity: chosen ? 1 : 0,
              duration: Motion.enter,
              curve: Motion.enterCurve,
              child: editor,
            ),
          ),
        ),
        RucSwitcher(
          fast: true,
          alignment: Alignment.centerLeft,
          child: chosen
              ? const SizedBox.shrink(key: ValueKey(true))
              : Text(l10n.bookingPickHint, key: const ValueKey(false), style: context.type.body),
        ),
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
                  child: RucNumberText(
                    clockText(value),
                    value: value.inMinutes,
                    style: t.figureM.copyWith(fontSize: 17),
                  ),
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

/// 一段时间的两端，单位分钟。拖动途中不在整分上，所以是小数。
typedef _Span = (double, double);

_Span _span(TimeRange range) => (
      range.from.inMicroseconds / Duration.microsecondsPerMinute,
      range.to.inMicroseconds / Duration.microsecondsPerMinute,
    );

class _SpanTween extends Tween<_Span> {
  _SpanTween({super.end});

  @override
  _Span lerp(double t) => (lerpDouble(begin!.$1, end!.$1, t)!, lerpDouble(begin!.$2, end!.$2, t)!);
}

/// 放大、缩小途中的一帧：时间轴的两端，单位分钟。
class _View {
  const _View(this.from, this.to);

  factory _View.of(TimeRange window) {
    final (from, to) = _span(window);
    return _View(from, to);
  }

  final double from;
  final double to;

  double at(double minutes, double width) => (minutes - from) / (to - from) * width;
  double x(Duration time, double width) => at(time.inMinutes.toDouble(), width);

  TimeRange get window => (from: _duration(from), to: _duration(to));
  static Duration _duration(double minutes) =>
      Duration(microseconds: (minutes * Duration.microsecondsPerMinute).round());

  @override
  bool operator ==(Object other) => other is _View && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

class _ViewTween extends Tween<_View> {
  _ViewTween({super.end});

  @override
  _View lerp(double t) => _View(lerpDouble(begin!.from, end!.from, t)!, lerpDouble(begin!.to, end!.to, t)!);
}
