/// 回答里的组件：模型用标签排好的几条数据（见 `agent/views.dart`）。
///
/// 时间线与「同一时段还可预约」照原型 v11 画；分组、列表、对比用现有卡片的外壳与行。
/// 只有一条、本身就是一张卡的数据（刚约的预约、代填的申请、待取消的预约）照原来的
/// 卡片画，卡上的操作一样不少。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/actions.dart';
import '../../agent/campus/session.dart';
import '../../agent/results.dart';
import '../../agent/views.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/ui.dart';
import '../mail/mail_page.dart';
import '../booking/room_timeline.dart' show clockText;
import '../card/card_format.dart';
import '../agenda/agenda_format.dart' show dueText;
import '../format.dart';
import '../browser/browser.dart';
import '../notices/open_notice.dart';
import '../visitor/visitor_page.dart' show visitorStatusText;
import 'action_cards.dart';
import 'figure_view.dart';
import 'place_view.dart';
import 'route_view.dart';
import 'result_cards.dart';

/// 一个组件。[openTimetable] 给时间线标题行上的「课表」。
class ViewComponent extends StatelessWidget {
  const ViewComponent({super.key, required this.part, this.openTimetable});

  final ComponentPart part;
  final VoidCallback? openTimetable;

  @override
  Widget build(BuildContext context) {
    final items = part.items;
    // 本身就是一张卡的，单独成卡；放在别的组件里也拆出来接在后面。
    final whole = [for (final i in items) if (_ownCard(i) != null) i];
    final rest = [for (final i in items) if (_ownCard(i) == null) i];
    // 时间线只排有时刻的那几种（课、日程、考试、预约）；别的（候选空间、成绩、通知）
    // 排不上线，另起一张列表接在后面。
    final timeline = part.layout == ViewLayout.timeline;
    bool onLine(ViewItem i) =>
        i is CourseItem || i is EventItem || i is ExamItem || i is ReservationItem || i is BookedItem || i is ActivityItem;
    final line = [for (final i in rest) if (!timeline || onLine(i)) i];
    final off = [for (final i in rest) if (timeline && !onLine(i)) i];
    final cards = <Widget>[
      if (line.isNotEmpty) _layout(context, line),
      if (off.isNotEmpty)
        ViewComponent(part: ComponentPart(layout: ViewLayout.list, title: null, items: off)),
      for (final i in whole) _ownCard(i)!,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, card) in cards.indexed) ...[
          if (i > 0) const SizedBox(height: Gap.m),
          card,
        ],
      ],
    );
  }

  /// 单独成卡的数据：预约只有一条、不在时间线里时用原来的预约卡（能改用途）。
  Widget? _ownCard(ViewItem item) => switch (item) {
        CardItem(:final card) => ResultCard(card: card),
        final FigureItem figure => FigureView(item: figure, title: part.items.length == 1 ? part.title : null),
        final PlaceItem place when part.items.length == 1 => PlaceView(item: place),
        final RouteItem route => RouteView(item: route),
        final PluginCardItem card => PluginCardView(item: card, title: part.items.length == 1 ? part.title : null),
        final WeatherItem weather => WeatherView(item: weather, today: DateUtils.dateOnly(DateTime.now())),
        BookedItem(:final booking) when part.layout != ViewLayout.timeline && part.items.length == 1 =>
          SpaceBookedView(SpaceBookedCard(booking)),
        _ => null,
      };

  Widget _layout(BuildContext context, List<ViewItem> items) {
    final l10n = L10n.of(context);
    if (part.layout == ViewLayout.timeline) {
      return _Timeline(title: part.title ?? '', items: items, openTimetable: openTimetable);
    }
    if (part.layout == ViewLayout.compare && items.every((i) => i is BalanceItem || i is PowerItem)) {
      final balance = items.whereType<BalanceItem>().firstOrNull;
      final power = items.whereType<PowerItem>().firstOrNull;
      return ResultCard(card: BalanceCard(balance: balance?.cents, dorm: power?.dorm, kwh: power?.kwh));
    }
    final title = part.title ?? _defaultTitle(l10n, items);
    // 全是能换过去的候选：都换过了（各行都不再列）就整张收起，不留一张空卡。
    final swaps = [for (final i in items) if (i case SpaceItem(:final swap?, :final swapFrom?)) (swap, swapFrom)];
    if (swaps.isNotEmpty && swaps.length == items.length) {
      return ListenableBuilder(
        listenable: Listenable.merge({for (final (_, b) in swaps) b}.toList()),
        builder: (context, _) => RucMaybe(
          child: swaps.every((s) => s.$2.swapped.contains(s.$1))
              ? null
              : RucCard(
                  title: title,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final item in items) ItemRow(item: item)],
                  ),
                ),
        ),
      );
    }
    return RucCard(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final item in items) ItemRow(item: item)],
      ),
    );
  }

  static String _defaultTitle(L10n l10n, List<ViewItem> items) => switch (items.first) {
        CourseItem(:final course) => l10n.assistantCardDay(course.from, course.from),
        TodoItem() => l10n.todosTitle,
        GradeItem(:final term) => term,
        NoticeItem() => l10n.assistantCardNotices,
        PageItem() => l10n.assistantCardSearchResults,
        MailItem() => l10n.mailTitle,
        PlaceItem() => l10n.assistantCardPlaces,
        ReservationItem() || BookedItem() || SpaceItem() => l10n.assistantCardBooking,
        ActivityItem() => l10n.assistantCardActivities,
        VisitorItem() => l10n.assistantCardVisitor,
        EvaluationItem() => l10n.assistantCardEvaluation,
        BalanceItem() => l10n.assistantCardBalance,
        PowerItem() => l10n.assistantCardPower,
        ApplicationItem() || MatterItem() => l10n.assistantCardApplication,
        _ => '',
      };
}

/// 插件画的卡片：外框和标题是 App 的，里面由插件画。插件停用、删了，或画不出来时只剩标题和一句说明。
class PluginCardView extends StatelessWidget {
  const PluginCardView({super.key, required this.item, this.title});

  final PluginCardItem item;
  final String? title;

  @override
  Widget build(BuildContext context) => RucCard(
        title: title ?? item.title,
        child: PluginWrap<Object?>(
          point: SlotPoint(item.point, toJson: (data) => data, place: SlotPlace.card),
          only: item.plugin,
          data: item.data,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
            child: Text(L10n.of(context).assistantCardAppMissing, style: context.type.rowMeta),
          ),
        ),
      );
}

String _span(DateTime from, DateTime to) => '${clockText(Duration(hours: from.hour, minutes: from.minute))}–'
    '${clockText(Duration(hours: to.hour, minutes: to.minute))}';

String _clock(DateTime d) => clockText(Duration(hours: d.hour, minutes: d.minute));

/// 一条数据在列表里的一行：标题、一行附注，右侧可以有数字或一个操作。
class ItemRow extends ConsumerWidget {
  const ItemRow({super.key, required this.item});

  final ViewItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    String join(List<String?> parts) => parts.where((p) => p != null && p.isNotEmpty).join(' · ');
    return switch (item) {
      CourseItem(:final course) =>
        _Row(title: course.name, meta: join([_span(course.from, course.to), course.location])),
      EventItem(:final title, :final place, :final from, :final to, :final allDay) =>
        _Row(title: title, meta: join([allDay ? l10n.assistantAllDay : _span(from, to), place])),
      TodoItem(:final title, :final due, :final done) =>
        _Row(title: title, meta: dueText(l10n, due, DateTime.now(), short: true), faded: done),
      ExamItem(:final course, :final time, :final place, :final seat) =>
        _Row(title: course, meta: join([time, place, seat])),
      ReservationItem(:final place, :final status, :final from, :final to, :final periodText) => _Row(
          title: place,
          meta: join([from != null && to != null ? '${clockText(from)}–${clockText(to)}' : periodText, status]),
        ),
      BookedItem(:final booking) => ListenableBuilder(
          listenable: booking,
          builder: (context, _) {
            final undone = booking.state == SpaceBookingState.undone;
            final s = booking.slot;
            return _Row(
              title: s.place,
              meta: join([
                '${clockText(s.from)}–${clockText(s.to)}',
                undone ? l10n.assistantBookingUndone : l10n.assistantBooked,
              ]),
              faded: undone,
              trailing: _UndoButton(booking: booking),
            );
          },
        ),
      final SpaceItem space => _SpaceRow(space: space),
      ActivityItem(:final name, :final begin, :final end, :final place) => _Row(
          title: name,
          meta: join([formatDate(l10n, begin), _span(begin, end), place]),
        ),
      VisitorItem(:final visitors, :final from, :final campus, :final status) => _Row(
          title: visitors,
          meta: join([formatDate(l10n, from), campus, visitorStatusText(l10n, status)]),
        ),
      EvaluationItem(:final course, :final teacher, :final progress, :final score) => _Row(
          title: course,
          meta: join([
            teacher,
            switch (progress) {
              EvaluationProgress.unsaved => l10n.assistantEvaluationUnsaved,
              EvaluationProgress.saved => l10n.assistantEvaluationSaved,
              EvaluationProgress.submitted => l10n.assistantEvaluationDone,
            },
          ]),
          trailing: score == null ? null : Text(score, style: t.figureM),
        ),
      GradeItem(:final row) => _Row(
          title: row.course,
          meta: l10n.assistantCardCredits(_credits(row.credits)),
          trailing: Text(row.score, style: t.figureM),
        ),
      BalanceItem(:final cents) =>
        _Row(title: l10n.assistantCardBalance, trailing: Text(yuanSign(cents), style: t.figureM)),
      PowerItem(:final dorm, kwh: final value) =>
        _Row(title: dorm, trailing: Text('${kwh(value)} kWh', style: t.figureM)),
      NoticeItem(:final notice) => RucCompactRow(
          title: notice.title,
          badge: notice.pinned ? l10n.noticePinned : null,
          marked: !notice.read,
          trailing: formatMomentShort(l10n, notice.publishedAt),
          onTap: () => openNotice(context, notice),
        ),
      PageItem(:final page) => _PageRow(page: page),
      MailItem(:final mail) => MailRow(mail: mail),
      final PlaceItem place => PlaceRow(item: place),
      MatterItem(:final matter) => _Row(title: matter.name, meta: matter.departments.join(l10n.listSeparator)),
      ApplicationItem(:final application) =>
        _Row(title: application.name, meta: join([application.statusText, application.node])),
      // 单独成卡，见 [ViewComponent._ownCard]；不会排到这里。
      PluginCardItem() ||
      CardItem() ||
      RouteItem() ||
      WeatherItem() ||
      FigureItem() =>
        const SizedBox.shrink(),
    };
  }

  static String _credits(num n) => n == n.roundToDouble() ? '${n.round()}' : '$n';
}

class _Row extends StatelessWidget {
  const _Row({required this.title, this.meta, this.trailing, this.faded = false});

  final String title;
  final String? meta;
  final Widget? trailing;
  final bool faded;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs + 2, Gap.l, Gap.xs + 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StruckTitle(title, struck: faded),
                if (meta case final String m when m.isNotEmpty)
                  RucSwitcher(alignment: Alignment.topLeft, child: Text(m, key: ValueKey(m), style: t.rowMeta)),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: Gap.m), trailing!],
        ],
      ),
    );
  }
}

/// 撤销、完成以后划掉的标题：字色变灰，横线同时显出来。
class _StruckTitle extends StatelessWidget {
  const _StruckTitle(this.text, {required this.struck});

  final String text;
  final bool struck;

  @override
  Widget build(BuildContext context) {
    final style = context.type.rowTitle;
    final normal = style.color ?? context.colors.textPrimary;
    return FadedTint(
      faded: struck,
      builder: (context, tint) {
        // 横线与变灰走同一段：没有灰就没有线。
        final line = tint(const Color(0x00000000));
        return Text(
          text,
          style: style.copyWith(
            color: tint(normal),
            decoration: line.a > 0 ? TextDecoration.lineThrough : null,
            decorationColor: line,
          ),
        );
      },
    );
  }
}

/// 学校网站上的一页：标题下面一行，站名在左、日期在右；站名放不下时省略，日期不让。
class _PageRow extends StatelessWidget {
  const _PageRow({required this.page});

  final CampusPage page;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final date = page.date;
    return InkWell(
      onTap: () => openInApp(context, page.url, page.title),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs + 2, Gap.l, Gap.xs + 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(page.title, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
            Row(
              children: [
                Expanded(
                  child: Text(page.site ?? '', style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                if (date != null) ...[
                  const SizedBox(width: Gap.s),
                  Text(
                    formatMomentShort(L10n.of(context), date),
                    style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 刚约下的预约旁边的「撤销」；撤销中转圈，撤完或不能撤时不占位。
class _UndoButton extends ConsumerWidget {
  const _UndoButton({required this.booking, this.resize = true});

  final SpaceBooking booking;

  /// 见 [CardCorner.resize]。
  final bool resize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return CardCorner(
      resize: resize,
      booking.busy
          ? const Padding(padding: EdgeInsets.all(Gap.s), child: RucDelayedSpinner(size: 16))
          : booking.canUndo
          ? RucTextButton(
              label: l10n.assistantUndo,
              onPressed: () async {
                try {
                  await booking.undo();
                } on Object catch (error) {
                  if (context.mounted) await reportCardError(context, ref, error, title: l10n.assistantUndoFailed);
                }
              },
            )
          : null,
    );
  }
}

/// 一处能约的空间：地点，附注写时段、人数、位置；能换过去的给「换成这间」。
class _SpaceRow extends ConsumerWidget {
  const _SpaceRow({required this.space});

  final SpaceItem space;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final meta = [
      switch (space.platform) {
        SpacePlatform.community => l10n.assistantPlatformCommunity,
        SpacePlatform.rooms => l10n.assistantPlatformRooms,
      },
      if (space.needsApproval) l10n.assistantNeedsApproval,
      [for (final (a, b) in space.free) '${clockText(a)}–${clockText(b)}'].join(l10n.listSeparator),
      ?space.people,
      if (space.address.isNotEmpty) space.address,
    ].join(' · ');
    final booking = space.swapFrom;
    final target = space.swap;
    if (booking == null || target == null) return _Row(title: space.place, meta: meta);
    return ListenableBuilder(
      listenable: booking,
      builder: (context, _) {
        // 已经换过来了：这一行收起。
        if (booking.swapped.contains(target)) return const RucMaybe(child: null);
        return RucMaybe(
          child: _Row(
            title: space.place,
            meta: meta,
            trailing: CardCorner(
              booking.busy
                  ? const Padding(padding: EdgeInsets.all(Gap.s), child: RucDelayedSpinner(size: 16))
                  : booking.canSwapTo(target)
                  ? RucTextButton(
                      label: l10n.assistantSwapTo,
                      onPressed: () async {
                        try {
                          await booking.swapTo(target);
                        } on Object catch (error) {
                          if (!context.mounted) return;
                          final (title, shown) = switch (error) {
                            RebookFailed(:final cause) => (l10n.assistantSwapLost, cause),
                            SwapOldKept(:final cause) => (l10n.assistantSwapOldKept, cause),
                            _ => (l10n.assistantSwapFailed, error),
                          };
                          await reportCardError(context, ref, shown, title: title);
                        }
                      },
                    )
                  : null,
            ),
          ),
        );
      },
    );
  }
}

/// 按时刻排成一条线：左边开始时刻，中间一个圆点连成竖线，右边标题与附注。刚约下的
/// 预约那一段衬一块底色，附注里带「撤销」。
class _Timeline extends StatelessWidget {
  const _Timeline({required this.title, required this.items, required this.openTimetable});

  final String title;
  final List<ViewItem> items;
  final VoidCallback? openTimetable;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final ordered = [...items]..sort((a, b) {
        final x = a.start, y = b.start;
        if (x == null) return y == null ? 0 : 1;
        if (y == null) return -1;
        return x.compareTo(y);
      });
    return RucCard(
      title: title,
      action: openTimetable == null || !items.any((i) => i is CourseItem)
          ? null
          : RucTextButton(label: l10n.assistantLinkTimetable, onPressed: openTimetable!),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.l, 0),
        child: Column(
          children: [
            for (final (i, item) in ordered.indexed) _TimelineEntry(item: item, first: i == 0, last: i == ordered.length - 1),
          ],
        ),
      ),
    );
  }
}

class _TimelineEntry extends StatelessWidget {
  const _TimelineEntry({required this.item, required this.first, required this.last});

  final ViewItem item;

  /// 首尾两项决定竖线的两端：第一项的圆点以上、最后一项的圆点以下不画。
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    if (item is BookedItem) {
      // 里面按固有高度排版，撤销键没了以后的高度只能在外面这一层滑过去。
      return ListenableBuilder(listenable: item.booking, builder: (context, _) => RucResize(child: _entry(context)));
    }
    return _entry(context);
  }

  Widget _entry(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final item = this.item;
    String until(DateTime to) => l10n.assistantUntil(_clock(to));
    final (String time, String title, String meta, Color dot) = switch (item) {
      CourseItem(:final course) => (
          _clock(course.from),
          course.name,
          [course.location, until(course.to)].where((s) => s.isNotEmpty).join(' · '),
          course.tint == null ? c.textTertiary : c.courses[course.tint! % c.courses.length].text,
        ),
      EventItem(:final title, :final place, :final from, :final to, :final allDay) => (
          allDay ? l10n.assistantAllDay : _clock(from),
          title,
          [place, if (!allDay) until(to)].where((s) => s.isNotEmpty).join(' · '),
          c.textTertiary,
        ),
      ExamItem(:final course, :final time, :final place, :final seat) =>
        (
          item.start == null ? '' : _clock(item.start!),
          course,
          [if (item.start == null) time, ?place, ?seat].join(' · '),
          c.warning,
        ),
      ReservationItem(:final place, :final status, :final date, :final from, :final to, :final periodText) => (
          from == null ? '' : clockText(from),
          place,
          [if (to != null) l10n.assistantUntil(clockText(to)) else periodText, status].where((s) => s.isNotEmpty).join(' · '),
          c.brand,
        ),
      BookedItem(:final booking) => (
          clockText(booking.slot.from),
          booking.slot.place,
          [
            l10n.assistantUntil(clockText(booking.slot.to)),
            if (booking.purpose case final PurposeChoice p) p.current.name,
            if (booking.state == SpaceBookingState.undone) l10n.assistantUndone,
          ].join(' · '),
          c.brand,
        ),
      ActivityItem(:final name, :final begin, :final end, :final place) => (
          _clock(begin),
          name,
          [place, until(end)].where((s) => s.isNotEmpty).join(' · '),
          c.textTertiary,
        ),
      _ => ('', '', '', c.textTertiary),
    };
    final mine = item is BookedItem;
    final undone = item is BookedItem && item.booking.state == SpaceBookingState.undone;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _StruckTitle(title, struck: undone),
        Row(
          children: [
            Expanded(
              child: RucSwitcher(alignment: Alignment.topLeft, child: Text(meta, key: ValueKey(meta), style: t.rowMeta)),
            ),
            if (item is BookedItem) _UndoButton(booking: item.booking, resize: false),
          ],
        ),
      ],
    );
    // 预约那一段的标题在底块里，比别的项低一个内边距，时刻与圆点跟着往下，对齐标题。
    const minePadding = Gap.s;
    final drop = mine ? minePadding : 0.0;
    Widget segment(bool drawn) => SizedBox(
          width: 1.5,
          child: drawn ? ColoredBox(color: c.border) : null,
        );
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 52,
            child: Padding(
              padding: EdgeInsets.only(top: Gap.s + 2 + drop),
              child: Text(time, style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            ),
          ),
          SizedBox(
            width: 14,
            child: Column(
              children: [
                // 圆点以上这一段也要画线，否则每两项之间都断开一截。
                SizedBox(height: Gap.s + 6 + drop, child: segment(!first)),
                Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                Expanded(child: segment(!last)),
              ],
            ),
          ),
          const SizedBox(width: Gap.s),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.xs + 2),
              child: mine
                  ? Container(
                      padding: const EdgeInsets.fromLTRB(Gap.m - 2, minePadding, Gap.xs, Gap.xs),
                      decoration: ShapeDecoration(color: c.background, shape: rucShape(Radii.inner)),
                      child: body,
                    )
                  : body,
            ),
          ),
        ],
      ),
    );
  }
}
