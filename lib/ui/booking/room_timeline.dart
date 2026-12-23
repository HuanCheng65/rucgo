import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';

/// 一间房某天的时间轴。
///
/// 这是这一页真正要传达的东西：一整天里哪几段还空着。一根细线贯穿开放时段，可预约的
/// 每一段在线上画成一块，起止时刻直接写在块里——空闲是连成片还是碎成渣、具体几点到
/// 几点，看这一条就够，不必再配图例和说明。
///
/// **只区分「可约」与「约不了」两种，不区分「已过去」与「已被约走」。**服务端把
/// 这两件事混在同一个 `disableTime` 列表里给，数据上分不开。画成三种颜色就是在
/// 编造一个我们并不知道的区别。
class RoomTimeline extends StatelessWidget {
  const RoomTimeline({
    super.key,
    required this.day,
    this.height = 30,
    this.selection,
    this.onTapSlice,
  });

  final DayAvailability day;
  final double height;

  /// 已选中的时段，盖在可约的块上。选了以后块里不再写时刻，免得被盖住半截。
  final ({Duration from, Duration to})? selection;

  /// 点某一格的回调。给出的是那一格的起始时刻，约不了的格子不回调。
  ///
  /// 选时段就在这条时间轴上直接点，不另开一组下拉框：网页那套「开始时间」「结束
  /// 时间」两个下拉，要求人先在脑子里把图翻译成时刻再从列表里找回来。图本来就在
  /// 眼前，点它是最短的路径。
  final void Function(Duration at)? onTapSlice;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    if (day.slice <= Duration.zero) {
      // 这是服务端给的值，不该默默换一个，也不该当成约满。
      throw StateError('${day.date} 的时段粒度是 ${day.slice}，无法切分');
    }
    final free = freeIntervals(day);
    final span = (day.closesAt - day.opensAt).inMinutes;
    final line = ColoredBox(color: c.border, child: const SizedBox(height: 2));

    if (free.isEmpty || span <= 0) {
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Row(
          children: [
            Expanded(child: line),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.s + 2),
              child: Text(l10n.bookingFullyBooked, style: t.rowMeta.copyWith(color: c.textTertiary)),
            ),
            Expanded(child: line),
          ],
        ),
      );
    }

    // 块的高度是定死的，字号跟随系统放大到装得下为止。
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);
    final style = t.figureS.copyWith(fontSize: 11.5, color: c.onAvailable);
    final chosen = selection;

    return Semantics(
      label: l10n.bookingFreeRanges(intervalsText(free)),
      excludeSemantics: true,
      child: LayoutBuilder(builder: (context, box) {
        final width = box.maxWidth;
        double x(Duration at) => (at - day.opensAt).inMinutes / span * width;
        Widget block(({Duration from, Duration to}) range, Color color, [Widget? child]) => Positioned(
              left: x(range.from),
              width: x(range.to) - x(range.from),
              top: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: ShapeDecoration(color: color, shape: rucShape(Radii.inner)),
                child: child,
              ),
            );
        final bar = SizedBox(
          height: height,
          child: Stack(
            children: [
              Positioned(left: 0, right: 0, top: height / 2 - 1, child: line),
              for (final range in free)
                block(
                  range,
                  c.available,
                  chosen != null
                      ? null
                      : _label(range, x(range.to) - x(range.from), style, scaler),
                ),
              if (chosen != null) block(chosen, c.textPrimary),
            ],
          ),
        );
        final onTap = onTapSlice;
        if (onTap == null) return bar;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final step = day.slice.inMinutes;
            final count = (span / step).ceil();
            final index = (details.localPosition.dx / width * span / step).floor().clamp(0, count - 1);
            final at = day.opensAt + Duration(minutes: index * step);
            if (day.isFree(at, at + day.slice)) onTap(at);
          },
          child: bar,
        );
      }),
    );
  }

  /// 块里的时刻：放得下就写起止，放不下只写开始，再窄就不写，由刻度去读。
  Widget? _label(({Duration from, Duration to}) range, double width, TextStyle style, TextScaler scaler) {
    for (final text in [intervalsText([range]), _clock(range.from)]) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final fits = painter.width + Gap.s + Gap.xs <= width;
      painter.dispose();
      if (!fits) continue;
      return Padding(
        padding: const EdgeInsets.only(left: Gap.s),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(text, style: style, textScaler: scaler, maxLines: 1, softWrap: false),
        ),
      );
    }
    return null;
  }
}

/// 时间轴的刻度。只标四处上下，标满会挤成一团。
///
/// **刻度只出现一次，不跟着每条时间轴各画一遍。**同一个场馆同一类空间的开放时段
/// 是一样的，每行重复一遍纯属噪音；只有当某一行确实与众不同时才单独标它。
///
/// 每个时刻的左缘就是它在时间轴上的位置，所以左右留白要与时间轴相同。
class TimelineScale extends StatelessWidget {
  const TimelineScale({super.key, required this.day});

  final DayAvailability day;

  @override
  Widget build(BuildContext context) {
    final span = (day.closesAt - day.opensAt).inMinutes;
    if (span <= 0) return const SizedBox.shrink();
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);
    final style = context.type.figureS.copyWith(fontSize: 11, color: context.colors.textTertiary);
    final label = TextPainter(
      text: TextSpan(text: '00:00', style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final size = label.size;
    label.dispose();

    return ExcludeSemantics(
      child: LayoutBuilder(builder: (context, box) {
        double x(Duration at) => (at - day.opensAt).inMinutes / span * box.maxWidth;
        return SizedBox(
          height: size.height,
          child: Stack(
            children: [
              for (final tick in _ticks)
                // 靠近末尾、写不下的不写：往回挪就不在它该在的位置上了。
                if (x(tick) + size.width <= box.maxWidth)
                  Positioned(left: x(tick), child: Text(_clock(tick), style: style, textScaler: scaler)),
            ],
          ),
        );
      }),
    );
  }

  /// 落在开放时段内的整点刻度。
  ///
  /// 步长选到刻度数在四个上下：标满一天二十八个半小时格会挤成一条黑线，只标首末
  /// 两个又等于没标。整点而不是等分点——`12:40` 这种数字没人拿来想时间。
  List<Duration> get _ticks {
    final span = (day.closesAt - day.opensAt).inMinutes;
    final step = [1, 2, 3, 4, 6, 12]
        .map((hours) => Duration(hours: hours))
        .firstWhere((candidate) => span ~/ candidate.inMinutes <= 3,
            orElse: () => Duration(minutes: span));

    // 从开放时刻之后的第一个整点刻度起步：场馆若在 08:30 开门，标 09:00 而不是
    // 从 08:30 起每三小时。
    final unit = step.inMinutes;
    var at = Duration(minutes: (day.opensAt.inMinutes / unit).ceil() * unit);

    return [
      for (; at <= day.closesAt; at += step) at,
    ];
  }
}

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
List<({Duration from, Duration to})> freeIntervals(DayAvailability day) {
  final step = day.slice.inMinutes;
  if (step <= 0) return const [];

  final intervals = <({Duration from, Duration to})>[];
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
String intervalsText(List<({Duration from, Duration to})> intervals) =>
    intervals.map((i) => '${_clock(i.from)}–${_clock(i.to)}').join('、');

/// 供页面显示用的时刻文本。
String clockText(Duration at) => _clock(at);
