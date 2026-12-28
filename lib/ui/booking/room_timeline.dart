import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';

/// 一段时间，从零点起算。
typedef TimeRange = ({Duration from, Duration to});

/// 块里时刻的字号上限倍数：块的高度是定死的，跟随系统放大到装得下为止。
const _maxLabelScale = 1.4;

/// 一间房某天的时间轴。
///
/// 这是这一页真正要传达的东西：一整天里哪几段还空着。一根细线贯穿 [window]，可预约的
/// 每一段在线上画成一块，起止时刻跟着块写——空闲是连成片还是碎成渣、具体几点到
/// 几点，看这一条就够，不必再配图例和说明。
///
/// **只区分「可约」与「约不了」两种，不区分「已过去」与「已被约走」。**服务端把
/// 这两件事混在同一个 `disableTime` 列表里给，数据上分不开。画成三种颜色就是在
/// 编造一个我们并不知道的区别。
class RoomTimeline extends StatelessWidget {
  const RoomTimeline({super.key, required this.day, required this.window});

  final DayAvailability day;

  /// 从几点画到几点，见 [timelineWindow]。
  final TimeRange window;

  static const height = 32.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    if (day.slice <= Duration.zero) {
      // 这是服务端给的值，不该默默换一个，也不该当成约满。
      throw StateError('${day.date} 的时段粒度是 ${day.slice}，无法切分');
    }
    final free = freeIntervals(day);
    if (free.isEmpty) return const FullyBookedLine(height: height);

    return Semantics(
      label: l10n.bookingFreeRanges(intervalsText(free)),
      excludeSemantics: true,
      child: LayoutBuilder(builder: (context, box) {
        final width = box.maxWidth;
        final style = BlockLabelStyle.of(context);
        final labels = placeLabels(free, window, width, height, style);
        double x(Duration at) => positionIn(window, at) * width;
        final bar = SizedBox(
          height: height,
          child: Stack(
            children: [
              Positioned(left: 0, right: 0, top: height / 2 - 1, child: const TimelineTrack()),
              for (final (i, range) in free.indexed) ...[
                Positioned(
                  left: x(range.from),
                  width: x(range.to) - x(range.from),
                  top: 0,
                  bottom: 0,
                  child: FreeBlock(label: labels?[i], style: style),
                ),
                if (labels?[i] case final label? when !label.inside)
                  Positioned(
                    left: label.after ? x(range.to) : x(range.from) - label.width,
                    width: label.width,
                    top: 0,
                    bottom: 0,
                    child: OutsideLabel(label: label, style: style),
                  ),
              ],
            ],
          ),
        );
        if (labels != null) return bar;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            bar,
            const SizedBox(height: Gap.xs + 2),
            Wrap(
              spacing: Gap.m,
              runSpacing: Gap.xs,
              children: [
                for (final range in free)
                  Text(shortRange(range), style: style.text.copyWith(color: c.textSecondary), textScaler: style.scaler),
              ],
            ),
          ],
        );
      }),
    );
  }
}

/// 贯穿时间轴的那根细线。
class TimelineTrack extends StatelessWidget {
  const TimelineTrack({super.key});

  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: context.colors.border, child: const SizedBox(height: 2));
}

/// 一整天都约不了：细线中间写「当天已约满」。
class FullyBookedLine extends StatelessWidget {
  const FullyBookedLine({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Row(
          children: [
            const Expanded(child: TimelineTrack()),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.s + 2),
              child: Text(
                L10n.of(context).bookingFullyBooked,
                style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
              ),
            ),
            const Expanded(child: TimelineTrack()),
          ],
        ),
      );
}

/// 一段可预约的绿块，[label] 放得进块里时写在中间。
class FreeBlock extends StatelessWidget {
  const FreeBlock({super.key, required this.label, required this.style, this.live = false});

  final BlockLabel? label;
  final BlockLabelStyle style;

  /// 时间轴会放大缩小（选时段）：时刻换了写法、写不下了，淡入淡出。
  final bool live;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = this.label;
    final text = label == null || !label.inside
        ? null
        : Align(
            key: ValueKey(label.lines.join('\n')),
            widthFactor: 1,
            child: style.build(label, c.onAvailable),
          );
    return DecoratedBox(
      decoration: ShapeDecoration(color: c.available, shape: rucShape(Radii.inner)),
      child: text == null && !live
          ? null
          : ClipRect(
              child: OverflowBox(
                maxWidth: double.infinity,
                child: live
                    ? RucSwitcher(
                        fast: true,
                        alignment: Alignment.center,
                        child: text ?? const SizedBox.shrink(key: ValueKey(null)),
                      )
                    : text,
              ),
            ),
    );
  }
}

/// 块太窄时写在旁边空档里的时刻。底色盖住细线，字才读得清。
class OutsideLabel extends StatelessWidget {
  const OutsideLabel({super.key, required this.label, required this.style});

  final BlockLabel label;
  final BlockLabelStyle style;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: ColoredBox(
        color: c.surface,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: BlockLabel.outsidePadding),
          child: style.build(label, c.textSecondary),
        ),
      ),
    );
  }
}

/// 一段时刻写在哪里、怎么写。
class BlockLabel {
  const BlockLabel({required this.lines, required this.inside, this.after = true, this.width = 0});

  static const outsidePadding = 4.0;

  /// 一行「14–19」，或起止叠成的两行。
  final List<String> lines;

  /// 写在块里；否则写在块的一侧，[after] 为右侧，占 [width] 宽。
  final bool inside;
  final bool after;
  final double width;
}

/// 块里时刻的字样：一行与叠两行各一种字号。
class BlockLabelStyle {
  BlockLabelStyle._(this.text, this.scaler);

  factory BlockLabelStyle.of(BuildContext context) => BlockLabelStyle._(
        context.type.figureS.copyWith(fontSize: 11.5),
        MediaQuery.textScalerOf(context).clamp(maxScaleFactor: _maxLabelScale),
      );

  final TextStyle text;
  final TextScaler scaler;

  TextStyle _of(int lines) => lines == 1 ? text : text.copyWith(fontSize: 10.5, height: 1.18);

  Widget build(BlockLabel label, Color color) => Text(
        label.lines.join('\n'),
        style: _of(label.lines.length).copyWith(color: color),
        textScaler: scaler,
        textAlign: TextAlign.center,
        softWrap: false,
      );

  Size measure(List<String> lines) {
    final painter = TextPainter(
      text: TextSpan(text: lines.join('\n'), style: _of(lines.length)),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final size = painter.size;
    painter.dispose();
    return size;
  }
}

/// 给每一段的时刻找地方，保证每一段都写全。
///
/// 依次试：块里一行、块里叠两行、旁边的空档一行、旁边叠两行。只要有一段哪儿都放不下，
/// 就整条都不写、返回 null，由调用处在时间轴下面一并列出——有的写有的不写，读的人
/// 会以为没写的那段有别的意思。
List<BlockLabel>? placeLabels(
  List<TimeRange> free,
  TimeRange window,
  double width,
  double height,
  BlockLabelStyle style,
) {
  double x(Duration at) => positionIn(window, at) * width;
  final placed = <BlockLabel>[];
  // 左边已经占到哪里：上一块的右缘，或写在它右侧的时刻的右缘。
  var used = 0.0;
  for (final (i, range) in free.indexed) {
    final left = x(range.from), right = x(range.to);
    final next = i + 1 < free.length ? x(free[i + 1].from) : width;
    final one = [shortRange(range)];
    final two = [shortClock(range.from), shortClock(range.to)];
    final oneSize = style.measure(one), twoSize = style.measure(two);
    final stackable = twoSize.height <= height - 2;

    BlockLabel? label;
    if (oneSize.width + 10 <= right - left) {
      label = BlockLabel(lines: one, inside: true);
    } else if (stackable && twoSize.width + 3 <= right - left) {
      label = BlockLabel(lines: two, inside: true);
    }
    if (label != null) {
      used = right;
    } else {
      for (final (lines, size) in [(one, oneSize), if (stackable) (two, twoSize)]) {
        final need = size.width + BlockLabel.outsidePadding * 2;
        if (right + need + 2 <= next) {
          label = BlockLabel(lines: lines, inside: false, width: need);
          used = right + need;
          break;
        }
        if (left - need - 2 >= used) {
          label = BlockLabel(lines: lines, inside: false, after: false, width: need);
          used = right;
          break;
        }
      }
    }
    if (label == null) return null;
    placed.add(label);
  }
  return placed;
}

/// 时间轴的刻度。只标四处上下，标满会挤成一团。
///
/// **刻度只出现一次，不跟着每条时间轴各画一遍。**同一个场馆同一类空间的开放时段
/// 是一样的，每行重复一遍纯属噪音；只有当某一行确实与众不同时才单独标它。
///
/// 每个时刻的左缘就是它在时间轴上的位置，所以左右留白要与时间轴相同。
class TimelineScale extends StatelessWidget {
  const TimelineScale({super.key, required this.window, this.step});

  final TimeRange window;

  /// 隔多久标一个。不给就按 [window] 有多长定；放大的途中长短一直在变，由外面定死。
  final Duration? step;

  /// 步长选到刻度数在四个上下，时间轴放大后可以密一些。用整点而不是等分点——
  /// `12:40` 这种数字没人拿来想时间。
  static Duration stepFor(TimeRange window) {
    final hours = (window.to - window.from).inMinutes / 60;
    final most = hours <= 6 ? 6 : 4;
    return Duration(hours: [1, 2, 3, 4, 6].firstWhere((h) => hours / h <= most, orElse: () => 6));
  }

  @override
  Widget build(BuildContext context) {
    final span = window.to - window.from;
    if (span <= Duration.zero) return const SizedBox.shrink();
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: _maxLabelScale);
    final style = context.type.figureS.copyWith(fontSize: 11, color: context.colors.textTertiary);
    final label = TextPainter(
      text: TextSpan(text: '00:00', style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final size = label.size;
    label.dispose();

    final unit = (step ?? stepFor(window)).inMinutes;
    return ExcludeSemantics(
      child: LayoutBuilder(builder: (context, box) {
        double x(Duration at) => positionIn(window, at) * box.maxWidth;
        return SizedBox(
          height: size.height,
          child: Stack(
            children: [
              // 从 [window] 起点之后的第一个整点刻度起步：场馆若在 08:30 开门，标 09:00
              // 而不是从 08:30 起每三小时。
              for (var at = Duration(minutes: (window.from.inMinutes / unit).ceil() * unit);
                  at <= window.to;
                  at += Duration(minutes: unit))
                // 靠近末尾、写不下的不写：往回挪就不在它该在的位置上了。
                if (x(at) + size.width <= box.maxWidth)
                  Positioned(left: x(at), child: Text(_clock(at), style: style, textScaler: scaler)),
            ],
          ),
        );
      }),
    );
  }
}

/// 时间轴从几点画到几点。
///
/// 默认是开放时段。看今天时，已经过去的钟点只会占地方，从 [now] 所在的整点画起，余下的
/// 几段就宽得多；但至少留四小时，也不会把任何一段可约的裁掉。
TimeRange timelineWindow(Iterable<DayAvailability> days, DateTime now) {
  final opens = days.map((d) => d.opensAt).reduce(_earlier);
  final closes = days.map((d) => d.closesAt).reduce((a, b) => a > b ? a : b);
  final date = days.first.date;
  if (date.year != now.year || date.month != now.month || date.day != now.day) {
    return (from: opens, to: closes);
  }
  var from = _earlier(Duration(hours: now.hour), closes - const Duration(hours: 4));
  for (final day in days) {
    if (earliestFree(day) case final Duration free) from = _earlier(from, free);
  }
  return (from: from > opens ? from : opens, to: closes);
}

Duration _earlier(Duration a, Duration b) => a < b ? a : b;

/// [at] 在 [window] 里的位置，0 是起点，1 是终点。
double positionIn(TimeRange window, Duration at) =>
    (at - window.from).inMicroseconds / math.max(1, (window.to - window.from).inMicroseconds);

/// 时间轴上的短写：整点省去「:00」，也不补零，如「14」「9:30」。只用在时间轴的块上，
/// 上面就是写全的刻度，不会读错。
String shortClock(Duration at) {
  final m = at.inMinutes % 60;
  return m == 0 ? '${at.inHours}' : '${at.inHours}:${m.toString().padLeft(2, '0')}';
}

String shortRange(TimeRange range) => '${shortClock(range.from)}–${shortClock(range.to)}';

/// 这批房间共用的开放时段；只要有一间不同就返回 null。
///
/// 用来决定刻度画一次还是每行各画一次。实测同一类空间下都是 08:00–22:00，但这
/// 是数据碰巧如此，不是接口的承诺——静音舱与视听室完全可能各有各的作息。
DayAvailability? sharedWindow(List<Room> rooms) {
  if (rooms.isEmpty) return null;
  final first = rooms.first.availability;
  final same = rooms.every((room) =>
      room.availability.opensAt == first.opensAt &&
      room.availability.closesAt == first.closesAt);
  return same ? first : null;
}

/// 把「从零点起算」的时长写成时刻。
///
/// 不走 l10n：这是二十四小时制的钟点，`08:00` 在中英文里长得一样，套一层本地化
/// 只是多一层没有差别的间接。
String _clock(Duration at) {
  final minutes = at.inMinutes.round();
  final h = (minutes ~/ 60).toString().padLeft(2, '0');
  final m = (minutes % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

/// 这一天最早还能约上的时刻，全被占满时为空。
Duration? earliestFree(DayAvailability day) =>
    freeIntervals(day).firstOrNull?.from;

/// 把零散的可约格并成连续区间。
///
/// 时间轴看得出「空闲是连成片还是碎成渣」，但看不出具体几点到几点。定不定得下来
/// 往往就差这一句：一段两小时的空闲和四段各半小时，在图上占的宽度一样。
List<TimeRange> freeIntervals(DayAvailability day) {
  final step = day.slice.inMinutes;
  if (step <= 0) return const [];

  final intervals = <TimeRange>[];
  for (var at = day.opensAt;
      at < day.closesAt;
      at += Duration(minutes: step)) {
    final next = at + Duration(minutes: step);
    if (!day.isFree(at, next)) continue;

    final last = intervals.lastOrNull;
    if (last != null && last.to == at) {
      intervals[intervals.length - 1] = (from: last.from, to: next);
    } else {
      intervals.add((from: at, to: next));
    }
  }
  return intervals;
}

/// 把区间写成「14:30–19:30」，多段用顿号连起来。
String intervalsText(List<TimeRange> intervals) =>
    intervals.map((i) => '${_clock(i.from)}–${_clock(i.to)}').join('、');

/// 供页面显示用的时刻文本。
String clockText(Duration at) => _clock(at);
