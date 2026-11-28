import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../systems/booking/booking.dart';

/// 一间房某天的时间轴。
///
/// 这是这一页真正要传达的东西：一整天里哪几段还空着。用一条按时段切开的横条，
/// 比列一串「09:00-09:30 可约」有效得多——空闲是连成片还是碎成渣，一眼就看得出，
/// 而那正是决定去不去的关键。
///
/// **只区分「可约」与「约不了」两种，不区分「已过去」与「已被约走」。**服务端把
/// 这两件事混在同一个 `disableTime` 列表里给，数据上分不开。画成三种颜色就是在
/// 编造一个我们并不知道的区别。
class RoomTimeline extends StatelessWidget {
  const RoomTimeline({
    super.key,
    required this.day,
    this.height = 22,
    this.selection,
    this.onTapSlice,
  });

  final DayAvailability day;
  final double height;

  /// 已选中的时段，会以第三种颜色画出来。
  final ({Duration from, Duration to})? selection;

  /// 点某一格的回调。给出的是那一格的起始时刻。
  ///
  /// 选时段就在这条时间轴上直接点，不另开一组下拉框：网页那套「开始时间」「结束
  /// 时间」两个下拉，要求人先在脑子里把图翻译成时刻再从列表里找回来。图本来就在
  /// 眼前，点它是最短的路径。
  final void Function(Duration at)? onTapSlice;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final slices = _slices;
    final step = day.slice.inMinutes;

    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(Radii.mark),
      child: SizedBox(
        height: height,
        // 每格之间留一道缝，格子边界才看得出来。缝用背景色而不是描边：描边会让
        // 相邻的两个可约格看起来像两段互不相干的空闲。
        //
        // `stretch` 不能省：Row 默认在交叉轴上居中，而空的 [ColoredBox] 没有
        // 固有高度，居中的结果是每一格都被压成零高，整条时间轴看不见。
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 1,
          children: [
            for (final (index, free) in slices.indexed)
              Expanded(
                child: _Slice(
                  color: _colorOf(c, index, free, step),
                  onTap: free && onTapSlice != null
                      ? () => onTapSlice!(
                          day.opensAt + Duration(minutes: index * step))
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 第 [index] 格该是什么颜色。已选中的压过可约色。
  Color _colorOf(RucColors c, int index, bool free, int step) {
    final chosen = selection;
    if (free && chosen != null) {
      final at = day.opensAt + Duration(minutes: index * step);
      if (at >= chosen.from && at < chosen.to) return c.brand;
    }
    return free ? freeColor(c) : c.surfaceMuted;
  }

  /// 把开放时段按粒度切成一串「这一格能不能约」。
  List<bool> get _slices {
    final step = day.slice.inMinutes;
    if (step <= 0) {
      // 粒度为零会让下面的循环停不下来。这是服务端给的值，不该默默换一个。
      throw StateError('${day.date} 的时段粒度是 ${day.slice}，无法切分');
    }

    return [
      for (var at = day.opensAt;
          at < day.closesAt;
          at += Duration(minutes: step))
        day.isFree(at, at + Duration(minutes: step)),
    ];
  }
}

/// 时间轴上的一格。
///
/// 不可点时不套 [InkWell]：那会在不可约的格子上留下一片可点的水波纹，让人以为
/// 点了会有反应。
class _Slice extends StatelessWidget {
  const _Slice({required this.color, required this.onTap});

  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final box = ColoredBox(color: color);
    if (onTap == null) return box;
    return GestureDetector(
      onTap: onTap,
      // 半小时一格，在手机上只有十来个像素宽。`opaque` 让整格都接得住点击，
      // 否则只有画到颜色的地方响应，边缘点不中。
      behavior: HitTestBehavior.opaque,
      child: box,
    );
  }
}

/// 可约格的颜色。
///
/// **不能用 `brandMuted`。**那是给胶囊、角标当底色的极浅色，与 `surfaceMuted`
/// 的明度只差一点点；两者并排铺成一条时间轴时几乎分不出来，整条看起来是一片
/// 均匀的灰粉，等于什么也没说。这里要的是一眼看出哪段空着。
///
/// 由 `brand` 与 `surfaceMuted` 插值而来，不写死颜色值：深浅主题下这两个token
/// 各不相同，插值能跟着一起变，写死则必然在其中一个主题下失效。
Color freeColor(RucColors c) => Color.lerp(c.surfaceMuted, c.brand, 0.55)!;

/// 时间轴的刻度。只标四处，标满会挤成一团。
///
/// **刻度只出现一次，不跟着每条时间轴各画一遍。**同一个场馆同一类空间的开放时段
/// 是一样的，每行重复一遍纯属噪音；只有当某一行确实与众不同时才单独标它。
class TimelineScale extends StatelessWidget {
  const TimelineScale({super.key, required this.day});

  final DayAvailability day;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final span = (day.closesAt - day.opensAt).inMinutes;
    if (span <= 0) return const SizedBox.shrink();

    return SizedBox(
      height: 14,
      child: Stack(
        children: [
          for (final tick in _ticks)
            Align(
              // 用 [Alignment] 而不是自己算左偏移：标签宽度取决于字体与字号，
              // 估错就会在两端被裁掉。Alignment 是在「剩余空间」里插值的，天然
              // 保证标签不越界，代价是中间几个的位置略有偏移——读刻度的人不会
              // 去量像素，而两端不被裁掉是硬要求。
              alignment: Alignment(
                ((tick - day.opensAt).inMinutes / span) * 2 - 1,
                0,
              ),
              child: Text(
                _clock(tick),
                style: t.rowMeta.copyWith(fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }

  /// 落在开放时段内的整点刻度。
  ///
  /// 步长选到刻度数在五个上下：标满一天二十八个半小时格会挤成一条黑线，只标首末
  /// 两个又等于没标。整点而不是等分点——`12:40` 这种数字没人拿来想时间。
  List<Duration> get _ticks {
    final span = (day.closesAt - day.opensAt).inMinutes;
    final step = [1, 2, 3, 4, 6, 12]
        .map((hours) => Duration(hours: hours))
        .firstWhere((candidate) => span ~/ candidate.inMinutes <= 5,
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
