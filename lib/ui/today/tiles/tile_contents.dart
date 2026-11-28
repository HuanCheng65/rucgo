import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../design/components.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../net/http_client.dart';
import '../../../state/academic.dart';
import '../../../state/booking.dart';
import '../../../state/portal.dart';
import '../../../state/smartcard.dart';
import '../../../systems/booking/booking.dart';
import '../../../systems/portal/schedule.dart';
import '../../../systems/smartcard/smartcard.dart';
import '../../async_view.dart';
import '../../booking/booking_page.dart';
import '../../card/card_format.dart';
import '../../card/electricity_page.dart';
import '../../format.dart';
import '../../notices/open_notice.dart';
import '../schedule_rows.dart';
import '../upcoming_reservations.dart';
import 'tile_surface.dart';

/// 数据还没到、出错、要登录时，磁贴里画什么。
///
/// 磁贴是概览，地方小：不摆整块的错误页，一句话说清是哪种情况。要登录的点一下就去
/// 登录，其他错误点一下重试。原因的原话在对应的完整页面里。
class TileState<T> extends ConsumerWidget {
  const TileState({
    super.key,
    required this.value,
    required this.onRetry,
    this.color,
  });

  final AsyncValue<T> value;
  final VoidCallback onRetry;

  /// 字的颜色；放在有底色的磁贴里时要跟着底色换。
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final fg = color ?? context.colors.textTertiary;
    if (!value.hasError || value.isLoading) {
      return Center(child: Text('—', style: t.figureM.copyWith(color: fg)));
    }
    final (text, action) = switch (value.error) {
      SessionExpired(:final system) => (
          l10n.tileNeedsLogin,
          () => signIn(context, ref, system),
        ),
      AccessDenied() => (l10n.tileUnavailable, null),
      _ => (l10n.tileFailed, onRetry),
    };
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: action,
      child: Center(
        child: Text(text,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.rowMeta.copyWith(color: fg)),
      ),
    );
  }
}

/// 还没有数据时整块磁贴的样子：白底（或给定的底色）上一个 [TileState]。
Widget _pending<T>(AsyncValue<T> value, VoidCallback onRetry,
        {Color? color, Color? foreground}) =>
    TileSurface(
      color: color,
      child: TileState(value: value, onRetry: onRetry, color: foreground),
    );

/// 清单类磁贴：与原来的卡片同一个样子，标题一行，下面一行一条。
///
/// 高多少列多少条，列不下的不显示；只有一行高时标题下面只放第一条。
class _ListTile extends StatelessWidget {
  const _ListTile({
    required this.extent,
    required this.title,
    required this.count,
    required this.row,
  });

  final TileExtent extent;
  final String title;
  final int count;
  final Widget Function(int index) row;

  /// [RucCard] 标题行与 [RucCompactRow] 一行的高度。
  static const _head = 56.0;
  static const _row = 38.0;

  @override
  Widget build(BuildContext context) {
    final head = Padding(
      padding: extent.row
          ? const EdgeInsets.fromLTRB(Gap.xl, Gap.m, Gap.xl, 0)
          : const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.xl, Gap.xs),
      child: SizedBox(
        height: extent.row ? null : 36,
        child: Align(alignment: Alignment.centerLeft, child: TileLabel(title)),
      ),
    );
    return TileSurface(
      padding: EdgeInsets.zero,
      child: LayoutBuilder(builder: (context, box) {
        final fits =
            extent.row ? 1 : ((box.maxHeight - _head - Gap.s) / _row).floor();
        return TileClip(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              head,
              for (var i = 0; i < count && i < fits; i++) row(i),
            ],
          ),
        );
      }),
    );
  }
}

/// 网格里相邻两块之间的空隙，也是一块磁贴里两块底之间的空隙。
const tileGap = Gap.m - 2;

// ---------------------------------------------------------------------------
// 今天的日程
// ---------------------------------------------------------------------------

/// 今天的日程：接下来那件事最大，今天剩下的排在它下面。来源见 [ScheduleNext]。
class ScheduleTile extends ConsumerWidget {
  const ScheduleTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(todayScheduleProvider);
    final courses = ref.watch(scheduleCoursesProvider).value ?? const {};
    if (!day.showsValue) {
      return _pending(day, () => ref.invalidate(todayScheduleProvider));
    }
    return _day(context, day.requireValue, courses);
  }

  Widget _day(BuildContext context, ScheduleDay day,
      Map<String, ({String course, int tint})> courses) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final hm = DateFormat.Hm();
    final now = DateTime.now();

    final allDay = [for (final e in day.events) if (e.allDay) e];
    final timed = [
      for (final e in day.events)
        if (!e.allDay && e.to.isAfter(now)) e,
    ]..sort((a, b) => a.from.compareTo(b.from));

    if (timed.isEmpty) {
      return TileSurface(
        padding: const EdgeInsets.all(Gap.xl + 2),
        child: Align(
          alignment: extent.row ? Alignment.centerLeft : Alignment.topLeft,
          child: Text(l10n.scheduleNothingLeft,
              style: extent.wide ? t.heading : t.rowTitle),
        ),
      );
    }
    final next = timed.first;
    final course = courses[next.title];
    String name(ScheduleEvent e) => courses[e.title]?.course ?? e.title;

    // 一行：下一件的时刻与名字，宽了带上地点。
    if (extent.row) {
      return TileSurface(
        child: Row(
          children: [
            Text(hm.format(next.from), style: t.figureS),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Text(
                [name(next), if (extent.w >= 4) next.location]
                    .where((s) => s.isNotEmpty)
                    .join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.rowTitle,
              ),
            ),
          ],
        ),
      );
    }

    // 细长：只列时刻。
    if (extent.tall) {
      return TileSurface(
        padding: const EdgeInsets.all(Gap.m),
        child: TileClip(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in timed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                  child: Text(hm.format(e.from), style: t.figureS),
                ),
            ],
          ),
        ),
      );
    }

    // 方块：整块用这门课的颜色，只放下一件。
    if (extent.block) {
      final tint = course == null ? null : c.courses[course.tint % c.courses.length];
      final fg = tint?.text ?? c.textPrimary;
      final soft = tint == null ? c.textSecondary : fg.withValues(alpha: 0.78);
      return TileSurface(
        color: tint?.surface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TileFigure(Text(hm.format(next.from), style: t.figureL.copyWith(color: fg))),
            const Spacer(),
            Text(name(next),
                maxLines: extent.h >= 3 ? 3 : 2,
                overflow: TextOverflow.ellipsis,
                style: t.rowTitle.copyWith(color: fg, fontWeight: FontWeight.w600)),
            if (next.location.isNotEmpty)
              Text(next.location,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.rowMeta.copyWith(color: soft)),
          ],
        ),
      );
    }

    // 宽块：与原来的日程卡片一样，下一件单独一块，其余的排在下面的白底里。
    final later = timed.skip(1).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (allDay.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.s),
            child: Text(allDay.map((e) => e.title).join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.label.copyWith(color: c.brand)),
          ),
        if (later.isEmpty)
          Expanded(child: ScheduleNext(event: next, course: course))
        else ...[
          ScheduleNext(event: next, course: course),
          const SizedBox(height: tileGap),
          Expanded(
            child: TileSurface(
              padding: const EdgeInsets.symmetric(vertical: Gap.s),
              child: TileClip(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final e in later)
                      ScheduleLater(event: e, course: courses[e.title]),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 我的预约
// ---------------------------------------------------------------------------

class ReservationsTile extends ConsumerWidget {
  const ReservationsTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final records = ref.watch(myReservationsProvider);
    if (!records.showsValue) {
      return _pending(records, () => ref.invalidate(myReservationsProvider));
    }
    final upcoming = upcomingReservations(records.requireValue);
    if (upcoming.isEmpty) return _NoReservations(extent: extent);
    String when((Reservation, bool) item) => item.$2
        ? l10n.todayReservationTomorrow(reservationSpan(item.$1))
        : l10n.todayReservationToday(reservationSpan(item.$1));

    if (extent.block) {
      final t = context.type;
      return TileSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TileLabel(l10n.bookingMine),
            const Spacer(),
            Text(when(upcoming.first), style: t.rowMeta),
            Text(upcoming.first.$1.roomName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
          ],
        ),
      );
    }
    return _ListTile(
      extent: extent,
      title: l10n.bookingMine,
      count: upcoming.length,
      row: (i) => RucCompactRow(
          title: upcoming[i].$1.roomName, trailing: when(upcoming[i])),
    );
  }
}

/// 今明两天没有预约：磁贴留在原处，变成订一间的入口。
///
/// 磁贴是人自己排的，一块突然收起、下面整体往上挪，会打乱记住的位置；空着又没有
/// 用处。这时最可能要做的就是去订，点一下直接到「预约空间」。
class _NoReservations extends StatelessWidget {
  const _NoReservations({required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final message = Text(l10n.tileNoReservations,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: t.rowTitle.copyWith(color: c.textSecondary));
    final action = Text(l10n.tileGoBook, style: t.action);
    return TileTap(
      onTap: () => Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const BookingPage())),
      child: TileSurface(
        child: extent.row
            ? Row(
                children: [
                  Expanded(child: message),
                  const SizedBox(width: Gap.m),
                  action,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TileLabel(l10n.bookingMine),
                  const Spacer(),
                  message,
                  const SizedBox(height: Gap.xs),
                  action,
                ],
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 余额与电量
// ---------------------------------------------------------------------------

/// 一个数的磁贴：标签在上，数在下。窄的时候数用小一号的字。
class _FigureTile extends StatelessWidget {
  const _FigureTile({
    required this.extent,
    required this.label,
    required this.figure,
    this.trailing,
    this.color,
    this.foreground,
  });

  final TileExtent extent;
  final String label;
  final Widget Function(TextStyle style) figure;
  final String? trailing;
  final Color? color;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final fg = foreground ?? context.colors.textPrimary;
    final narrow = extent.single || extent.tall;
    final style = (narrow
            ? t.figureS
            : extent.h >= 2
                ? t.figureL
                : t.figureM)
        .copyWith(color: fg);
    return TileSurface(
      color: color,
      padding: narrow ? const EdgeInsets.all(Gap.m) : const EdgeInsets.all(Gap.l + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // 标签按自身宽度，右边的补充说明占满剩下的地方、靠右对齐：两边平分的话
          // 短标签后面空一大片，补充说明反而被截断。
          Row(
            children: [
              TileLabel(label, color: fg),
              if (trailing case final trailing?) ...[
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Text(trailing,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: context.type.label
                          .copyWith(color: fg.withValues(alpha: 0.78))),
                ),
              ],
            ],
          ),
          TileFigure(figure(style)),
        ],
      ),
    );
  }
}

class BalanceTile extends ConsumerWidget {
  const BalanceTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final account = ref.watch(cardAccountProvider);
    if (!account.showsValue) {
      return _pending(account, () => ref.invalidate(cardAccountProvider),
          color: c.cardSurface, foreground: c.onCardSurface);
    }
    // 宽了才带本月支出，与校园卡页流水上方的那个数同一个算法。
    final spent = extent.w >= 3
        ? ref
            .watch(monthTradesProvider((thisMonth(), TradeKind.all)))
            .value
            ?.where((trade) => trade.amount < 0)
            .fold<int>(0, (sum, trade) => sum + trade.amount)
        : null;
    return _FigureTile(
      extent: extent,
      label: l10n.cardBalance,
      color: c.cardSurface,
      foreground: c.onCardSurface,
      trailing: spent == null ? null : l10n.tileMonthSpent(yuanSign(spent)),
      figure: (style) => Text(yuanSign(account.requireValue.balance), style: style),
    );
  }
}

class PowerTile extends ConsumerWidget {
  const PowerTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final power = ref.watch(dormPowerProvider);
    if (!power.showsValue) {
      return _pending(power, () => ref.invalidate(dormPowerProvider));
    }
    final p = power.requireValue;
    final reading = p.power;
    return _FigureTile(
      extent: extent,
      label: l10n.cardElectricity,
      trailing: extent.w >= 3 && p.dorm != null ? dormLabel(p.dorm!) : null,
      figure: (style) => reading == null
          ? Text(l10n.dormChoose, style: context.type.heading)
          : FigureWithUnit(figure: kwh(reading.kwh), unit: l10n.unitKwh, style: style),
    );
  }
}

// ---------------------------------------------------------------------------
// 通知公告
// ---------------------------------------------------------------------------

class NoticesTile extends ConsumerWidget {
  const NoticesTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final state = ref.watch(noticePreviewProvider);
    if (!state.showsValue) {
      return _pending(state, () => ref.invalidate(noticePreviewProvider));
    }
    final items = state.requireValue.items;
    if (items.isEmpty) {
      return TileSurface(
        child: Center(child: Text(l10n.noticesEmpty, style: context.type.rowMeta)),
      );
    }
    return _ListTile(
      extent: extent,
      title: l10n.cardNotices,
      count: items.length,
      row: (i) => RucCompactRow(
        title: items[i].title,
        trailing: formatMomentShort(l10n, items[i].publishedAt),
        badge: items[i].pinned ? l10n.noticePinned : null,
        marked: !items[i].read,
        onTap: () => openNotice(context, items[i]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 考试、空闲教室
// ---------------------------------------------------------------------------

class ExamTile extends ConsumerWidget {
  const ExamTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final exams = ref.watch(examsProvider);
    if (!exams.showsValue) {
      return _pending(exams, () => ref.invalidate(examsProvider));
    }
    // 考试表本身按时间排，第一场就是最早的那场。时间是展示文字，照原样写。
    final all = [for (final (_, list) in exams.requireValue) ...list];
    if (all.isEmpty) {
      return TileSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TileLabel(l10n.examsTitle),
            Text(l10n.examsEmpty, maxLines: 2, style: t.rowMeta),
          ],
        ),
      );
    }
    if (extent.row || extent.wide) {
      return _ListTile(
        extent: extent,
        title: l10n.examsTitle,
        count: all.length,
        row: (i) => RucCompactRow(title: all[i].course, trailing: all[i].time),
      );
    }
    final first = all.first;
    final where = [?first.room, if (first.seat case final s?) l10n.examsSeat(s)]
        .join(' · ');
    return TileSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TileLabel(l10n.tileNextExam),
          const Spacer(),
          Text(first.course,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
          Text(first.time,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
          if (where.isNotEmpty)
            Text(where,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
        ],
      ),
    );
  }
}

class FreeRoomsTile extends ConsumerWidget {
  const FreeRoomsTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final now = ref.watch(freeRoomsNowProvider);
    if (!now.showsValue) {
      return _pending(now, () => ref.invalidate(freeRoomsNowProvider));
    }
    final n = now.requireValue;
    if (n == null) {
      return TileSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TileLabel(l10n.freeRoomsTitle),
            Text(l10n.tileFreeRoomsClosed,
                maxLines: 2, style: context.type.rowMeta),
          ],
        ),
      );
    }
    String clock(Duration d) =>
        '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}';
    final period = l10n.freeRoomsPeriod(clock(n.period.from), clock(n.period.to));
    final narrow = extent.single || extent.tall;
    return _FigureTile(
      extent: extent,
      label: narrow ? l10n.tileFreeRoomsShort : l10n.freeRoomsTitle,
      // 两格宽放不下时段，只给数。
      trailing: extent.w >= 3
          ? '$period · ${l10n.tileFreeRoomsBest(n.best.name, n.best.free)}'
          : null,
      figure: (style) => Text('${n.total}', style: style),
    );
  }
}

// ---------------------------------------------------------------------------
// 功能与操作：图标加名字
// ---------------------------------------------------------------------------

class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.extent,
    required this.icon,
    required this.label,
  });

  final TileExtent extent;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final small = extent.single || extent.tall;
    final mark = DecoratedBox(
      decoration: ShapeDecoration(
        color: c.surfaceMuted,
        shape: rucShape(Radii.inner),
      ),
      child: Padding(
        padding: EdgeInsets.all(small ? 7 : 9),
        child: Icon(icon, size: small ? 20 : 24, color: c.textPrimary),
      ),
    );
    if (small) {
      return TileSurface(
        padding: const EdgeInsets.all(Gap.xs),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            mark,
            const SizedBox(height: Gap.xs + 2),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.rowMeta.copyWith(color: c.textPrimary)),
          ],
        ),
      );
    }
    if (extent.row) {
      return TileSurface(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l),
        child: Row(
          children: [
            mark,
            const SizedBox(width: Gap.m),
            Expanded(
              child: Text(label,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
            ),
          ],
        ),
      );
    }
    return TileSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          mark,
          Text(label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
