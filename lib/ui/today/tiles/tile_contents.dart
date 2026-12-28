/// 「今天」页各磁贴的内容，按同一套规范排（样稿见 build/mock/tiles-spec.html）：
///
/// - **版式只有一种**：标签在左上，任何状态都不去掉；补充说明在标签同一行靠右，
///   放不下就整段不放；主体是这块最重要的一样东西，贴底；清单从标签下面往下排。
/// - **字号三档**：高两格以上的主体用大号，一行高的用中号，1×1 用小号。
/// - **四种状态**：正常、没有内容、需要登录或出错、加载中。没有内容时给一样接下来
///   用得上的东西，不留一大块空白。
/// - **颜色**：余额用人大红，下一节课用这门课的颜色，其余白底。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../agenda/agenda.dart';
import '../../../l10n/l10n.dart';
import '../../../net/http_client.dart';
import '../../../plugins/points.dart';
import '../../../state/academic.dart';
import '../../../state/agenda.dart';
import '../../../state/agenda_book.dart';
import '../../../state/booking.dart';
import '../../../state/evaluation.dart';
import '../../../state/grade_watch.dart';
import '../../../state/hall.dart';
import '../../../state/portal.dart';
import '../../../state/smartcard.dart';
import '../../../state/sports.dart';
import '../../../state/term_calendar.dart';
import '../../../state/today_settings.dart';
import '../../../systems/booking/booking.dart';
import '../../../systems/hall/hall.dart';
import '../../../systems/portal/schedule.dart';
import '../../../systems/smartcard/smartcard.dart';
import '../../../systems/sports/traffic.dart';
import '../../agenda/agenda_format.dart' show todoDueColor, dueText;
import '../../async_view.dart';
import '../../booking/booking_page.dart';
import '../../booking/room_timeline.dart';
import '../../card/card_format.dart';
import '../../card/electricity_page.dart';
import '../../format.dart';
import '../../notices/open_notice.dart';
import '../upcoming_reservations.dart';
import 'tile_levels.dart';
import 'tile_options.dart';
import 'tile_surface.dart';

/// 网格里相邻两块之间的空隙，也是一块磁贴里两块底之间的空隙。
const tileGap = Gap.m - 2;

// ---------------------------------------------------------------------------
// 骨架
// ---------------------------------------------------------------------------

/// 一块磁贴的骨架：标签行在上，主体在下。
///
/// 给了 [rows] 就是清单：从标签下面开始往下排，放得下几行列几行，不露半行；
/// 否则 [body] 贴底。
class TileFrame extends StatelessWidget {
  const TileFrame({
    super.key,
    required this.extent,
    required this.label,
    this.body,
    this.rows,
    this.meta,
    this.color,
    this.foreground,
    this.turn,
    this.tone,
  }) : assert((body == null) != (rows == null), '主体与清单只给一样');

  final TileExtent extent;
  final String label;
  final String? meta;
  final Widget? body;

  /// 清单的各行，每行 [_Row.height] 高。
  final List<Widget>? rows;
  final Color? color;

  /// 底色不是白的时候，字跟着换的颜色。
  final Color? foreground;

  /// 主体说的是哪一件事。它变了，或主体换了一种（占位换成了数、出错换成了清单），新旧交替
  /// 淡入淡出；没变就是同一件事更新了数，原地换。
  final Object? turn;

  /// 底色是哪一种（课程色板里的第几个）。变了整块交替：底色单独跳过去会闪一下。
  final Object? tone;

  @override
  Widget build(BuildContext context) => RucSwitcher(
        child: KeyedSubtree(key: ValueKey(tone), child: _face(context)),
      );

  Widget _face(BuildContext context) {
    final rows = this.rows;
    final t = context.type;
    final level = TileLevelScope.of(context);
    // 紧急时整块已经由网格换成反色主题，这里自带的底色（课的颜色、余额的红）让位。
    final urgent = level == TileLevel.urgent;
    final color = urgent ? null : this.color;
    final foreground = urgent ? null : this.foreground;
    final soft = foreground?.withValues(alpha: 0.78) ?? context.colors.textSecondary;
    final style = t.rowMeta.copyWith(color: soft, fontWeight: FontWeight.w500);
    // 注意：标签变人大红。红底上（余额）红字看不见，改成加粗加下划线。
    final labelStyle = level != TileLevel.attention
        ? style
        : foreground == null
            ? style.copyWith(color: context.colors.brand, fontWeight: FontWeight.w700)
            : style.copyWith(
                color: foreground,
                fontWeight: FontWeight.w700,
                decoration: TextDecoration.underline,
                decorationColor: foreground);
    // 宽 1 左右只留 12：留 18 的话一格宽只剩 44，一句话都放不下。
    final padding = extent.single
        ? const EdgeInsets.fromLTRB(Gap.m, Gap.m - 1, Gap.m, Gap.m - 1)
        : extent.w == 1
            ? const EdgeInsets.fromLTRB(Gap.m, Gap.l - 2, Gap.m, Gap.l - 2)
            : extent.h == 1
            ? const EdgeInsets.fromLTRB(Gap.l, Gap.m + 1, Gap.l, Gap.m + 1)
            : const EdgeInsets.fromLTRB(Gap.l + 2, Gap.l, Gap.l + 2, Gap.l);
    final head = Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Flexible(
          flex: 0,
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: labelStyle),
        ),
        if (meta case final meta?) ...[
          const SizedBox(width: Gap.m - 2),
          Expanded(child: _Meta(meta, style: style)),
        ],
      ],
    );
    return TileSurface(
      color: color,
      padding: padding,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: foreground),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            head,
            Expanded(
              child: RucSwitcher(
                alignment: rows == null ? Alignment.bottomLeft : Alignment.topLeft,
                child: KeyedSubtree(
                  key: ValueKey((rows == null ? body.runtimeType : List, turn)),
                  child: rows == null
                      ? Align(
                          alignment: Alignment.bottomLeft,
                          child: SizedBox(width: double.infinity, child: body),
                        )
                      : _list(rows),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(List<Widget> rows) => Padding(
        padding: const EdgeInsets.only(top: Gap.xs),
        child: LayoutBuilder(builder: (context, box) {
          final fit = (box.maxHeight / _Row.height).floor();
          // 行数够填满时，各行均分整块高度：只列整行的话，余下不到一行的
          // 高度会全堆在底下，像是少了点什么。
          if (rows.length >= fit && fit > 0) {
            return ClipRect(
              clipper: const _ClipRows(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final row in rows.take(fit)) Expanded(child: Center(child: row)),
                ],
              ),
            );
          }
          // 只裁上下：未读的点挂在左边的空白里，左右裁掉就看不见了。
          return ClipRect(
            clipper: const _ClipRows(),
            child: OverflowBox(
              alignment: Alignment.topLeft,
              maxHeight: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: rows.take(fit).toList(),
              ),
            ),
          );
        }),
      );
}

/// 清单只裁上下，左右各让出一段：未读的点挂在左边的空白里。
class _ClipRows extends CustomClipper<Rect> {
  const _ClipRows();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(-Gap.l, 0, size.width + Gap.l, size.height);

  @override
  bool shouldReclip(_ClipRows oldClipper) => false;
}

/// 补充说明：靠右；放不下就整段不放，不截成省略号——截掉一半的说明比没有更难读。
class _Meta extends StatelessWidget {
  const _Meta(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        // 量的时候要用与画出来同一套样式：Text 会并上外层的默认字体，TextPainter
        // 不会，不并的话量出来的宽度与画出来的对不上。
        final painter = TextPainter(
          text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        if (painter.width > box.maxWidth) return const SizedBox.shrink();
        return Text(text, maxLines: 1, textAlign: TextAlign.end, style: style);
      });
}

/// 主体的字号，按形状分三档。
TextStyle tileFigure(BuildContext context, TileExtent extent) {
  final t = context.type;
  if (extent.single || extent.w == 1) return t.figureS;
  return extent.h == 1 ? t.figureM : t.figureL;
}

/// 一个数，地方窄就缩小，不折行。
class _Figure extends StatelessWidget {
  const _Figure(this.child);

  final Widget child;

  @override
  Widget build(BuildContext context) => FittedBox(
      fit: BoxFit.scaleDown, alignment: Alignment.bottomLeft, child: child);
}

/// 一行高的磁贴的主体：粗一点的时刻或数，后面跟一句话。
class _Line extends StatelessWidget {
  const _Line({this.lead, required this.text, this.trailing, this.dim = false});

  final String? lead;
  final String text;
  final Widget? trailing;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        if (lead case final lead?) ...[
          Text(lead, style: t.figureS),
          const SizedBox(width: Gap.s + 1),
        ],
        Expanded(
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.rowTitle.copyWith(color: dim ? context.colors.textSecondary : null)),
        ),
        ?trailing,
      ],
    );
  }
}

/// 清单里的一行：左边时刻或日期，中间一句话，右边一点补充。
class _Row extends StatelessWidget {
  const _Row({
    this.lead,
    required this.text,
    this.trailing,
    this.trailingColor,
    this.marked,
    this.dim = false,
    this.onTap,
  });

  final String? lead;
  final String text;
  final String? trailing;

  /// 行尾的字用别的颜色（到期的待办）。
  final Color? trailingColor;

  /// 未读：字加粗，左边空白里挂一个点，与通知列表一样。读过以后点淡掉。不分已读未读的
  /// 清单为 null。
  final bool? marked;

  /// 已经过去的：整行淡一些。
  final bool dim;
  final VoidCallback? onTap;

  static const height = 32.0;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final row = Opacity(
      opacity: dim ? 0.45 : 1,
      child: SizedBox(
      height: height,
      child: Row(
        children: [
          if (lead case final lead?)
            SizedBox(width: 50, child: Text(lead, style: t.figureS.copyWith(fontSize: 14))),
          Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.rowTitle.copyWith(fontWeight: marked ?? false ? FontWeight.w600 : null)),
          ),
          if (trailing case final trailing?) ...[
            const SizedBox(width: Gap.s),
            Text(trailing, style: t.rowMeta.copyWith(color: trailingColor)),
          ],
        ],
      ),
      ),
    );
    final marker = marked != null
        ? Stack(
            clipBehavior: Clip.none,
            children: [
              row,
              Positioned(
                left: -11,
                top: height / 2 - 3,
                child: AnimatedOpacity(
                  opacity: marked! ? 1 : 0,
                  duration: Motion.enter,
                  curve: Motion.enterCurve,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle),
                  ),
                ),
              ),
            ],
          )
        : row;
    if (onTap == null) return marker;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: marker);
  }
}

/// 网格一格多高。磁贴内容按它算能列几行。
class TileCell extends InheritedWidget {
  const TileCell({super.key, required this.size, required super.child});

  final double size;

  static double of(BuildContext context) {
    final cell = context.dependOnInheritedWidgetOfExactType<TileCell>();
    if (cell == null) throw StateError('磁贴要放在网格（TileBoard）里，网格给出一格多高');
    return cell.size;
  }

  @override
  bool updateShouldNotify(TileCell old) => size != old.size;
}

/// 没有内容、出错时主体位置上的一句话，可以带一个动作。
class _Note extends StatelessWidget {
  const _Note(this.text, {this.action, this.onAction, required this.extent, this.foreground});

  final String? text;
  final String? action;
  final VoidCallback? onAction;
  final TileExtent extent;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final soft = foreground?.withValues(alpha: 0.78) ?? context.colors.textSecondary;
    final act = action == null
        ? null
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onAction,
            child: Text(action!,
                style: t.action.copyWith(
                    color: foreground,
                    decoration: foreground == null ? null : TextDecoration.underline,
                    decorationColor: foreground)),
          );
    final message = text == null
        ? null
        : Text(text!,
            maxLines: extent.h == 1 || extent.single ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: t.rowMeta.copyWith(color: soft));
    // 一行高、1×1：一句话与动作排成一行，地方不够先省掉那句话。
    if (extent.h == 1 || extent.single) {
      return Row(
        children: [
          if (message != null && !extent.single) Expanded(child: message),
          if (message != null && extent.single && act == null) Expanded(child: message),
          ?act,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ?message,
        if (act != null) ...[const SizedBox(height: Gap.xs), act],
      ],
    );
  }
}

/// 数据还没到、出错、要登录时的磁贴：标签照留，主体换成状态。
///
/// 与有内容时用同一个 [TileFrame]：取到以后只有主体交替，标签与底不动。
Widget tileState<T>({
  required AsyncValue<T> value,
  required VoidCallback onRetry,
  required TileExtent extent,
  required String label,
  Color? color,
  Color? foreground,
}) =>
    TileFrame(
      extent: extent,
      label: label,
      color: color,
      foreground: foreground,
      turn: value.hasError && !value.isLoading ? 'failed' : 'loading',
      body: TileState<T>(value: value, onRetry: onRetry, extent: extent, foreground: foreground),
    );

class TileState<T> extends ConsumerWidget {
  const TileState({
    super.key,
    required this.value,
    required this.onRetry,
    required this.extent,
    this.foreground,
  });

  final AsyncValue<T> value;
  final VoidCallback onRetry;
  final TileExtent extent;
  final Color? foreground;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    if (!value.hasError || value.isLoading) {
      // 加载中：主体的位置上一块浅色占位，大小像将要出现的那个数。
      final figure = tileFigure(context, extent);
      return Align(
        alignment: Alignment.bottomLeft,
        heightFactor: 1,
        child: FractionallySizedBox(
          widthFactor: extent.single ? 0.8 : 0.55,
          child: Container(
            height: (figure.fontSize ?? 20) * 0.85,
            decoration: ShapeDecoration(
              color: (foreground ?? context.colors.textPrimary).withValues(alpha: 0.08),
              shape: rucShape(Radii.mark),
            ),
          ),
        ),
      );
    }
    return switch (value.error) {
      SessionExpired(:final system) => _Note(l10n.tileNeedsLogin,
          action: l10n.actionLogin,
          onAction: () => signIn(context, ref, system),
          extent: extent,
          foreground: foreground),
      AccessDenied() => _Note(l10n.tileUnavailable, extent: extent, foreground: foreground),
      _ => _Note(l10n.tileFailed,
          action: l10n.actionRetry, onAction: onRetry, extent: extent, foreground: foreground),
    };
  }
}

// ---------------------------------------------------------------------------
// 日程
// ---------------------------------------------------------------------------

/// 日程：今天剩下的；今天没了就是往后最近有安排的那一天。数据见 [ScheduleOutlook]。
///
/// 数据来自门户的日程中心，课、校历与用户自己加的日程已经由服务端并在一处。与
/// 「课表」页取的不是同一个来源：**调课只在日程里看得见**。课的颜色借课表的，同一
/// 门课两边是同一个颜色；只读本机缓存的课表，没缓存过就用中性色。
class ScheduleTile extends ConsumerWidget {
  const ScheduleTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final outlook = ref.watch(scheduleOutlookProvider);
    // 高块分成上下两张，与占位、没有安排时的一整块不是同一种样子：整块交替。
    Widget face(Widget child) =>
        RucSwitcher(child: KeyedSubtree(key: ValueKey(child.runtimeType), child: child));
    if (!outlook.showsValue) {
      return face(tileState(
        value: outlook,
        onRetry: () => ref.invalidate(scheduleOutlookProvider),
        extent: extent,
        label: l10n.tileNextClass,
      ));
    }
    final courses = ref.watch(scheduleCoursesProvider).value ?? const {};
    final o = outlook.requireValue;
    if (o.remaining.isNotEmpty) return face(_today(context, o, courses));
    final ahead = o.ahead;
    if (ahead == null) {
      return face(TileFrame(
        extent: extent,
        label: l10n.tileSchedule,
        body: _Note(l10n.tileNoScheduleSoon, extent: extent),
      ));
    }
    return face(_ahead(context, o, ahead, courses));
  }

  static String _name(ScheduleEvent e, Map<String, ({String course, int tint})> courses) =>
      courses[e.title]?.course ?? e.title;

  /// 节次写在日程的备注里：「课程:网络与通信01;上课时间：星期1 第7～9节;老师:…」。
  static String? _periods(L10n l10n, ScheduleEvent e) {
    final m = RegExp(r'第(\d+)～(\d+)节').firstMatch(e.note);
    return m == null ? null : l10n.timetablePeriods(int.parse(m[1]!), int.parse(m[2]!));
  }

  Widget _today(BuildContext context, ScheduleOutlook o,
      Map<String, ({String course, int tint})> courses) {
    final l10n = L10n.of(context);
    final hm = DateFormat.Hm();
    return _events(
      context,
      o.remaining,
      courses,
      label: l10n.tileNextClass,
      meta: (shape) => shape.w >= 4
          ? l10n.tileClassesLeft(o.remaining.length)
          : l10n.tileClassEnds(hm.format(o.remaining.first.to)),
      tinted: true,
    );
  }

  /// 今天剩下的与往后某一天用同一种排法：第一件单独一块、大号时刻，其余的列在
  /// 下面。不排成一张清单：事少的时候清单只占一两行，下面空出一大块。
  Widget _events(
    BuildContext context,
    List<ScheduleEvent> events,
    Map<String, ({String course, int tint})> courses, {
    required String label,
    required String? Function(TileExtent shape) meta,
    required bool tinted,
    String? rowPrefix,
  }) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final hm = DateFormat.Hm();
    final next = events.first;
    final turn = (next.title, next.from);
    final name = _name(next, courses);
    // 两格宽放不下节次，只写地点。
    final where = [
      if (next.location.isNotEmpty) next.location,
      if (extent.w >= 3) ?_periods(l10n, next),
    ].join(' · ');

    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: meta(extent),
        turn: turn,
        body: _Line(
          lead: [?rowPrefix, hm.format(next.from)].join(' '),
          text: [name, if (extent.w >= 4 && next.location.isNotEmpty) next.location].join(' · '),
        ),
      );
    }

    // 今天的下一节整块用这门课的颜色；课表里对不上的（自己加的日程）用白底。
    // 紧急时整块反色，课的颜色让位。
    final urgent = TileLevelScope.of(context) == TileLevel.urgent;
    final tone = tinted && !urgent ? courses[next.title]?.tint : null;
    final tint = tone == null ? null : c.courses[tone % c.courses.length];
    Widget nextBlock(TileExtent shape) => TileFrame(
          extent: shape,
          label: label,
          meta: meta(shape),
          color: tint?.surface,
          foreground: tint?.text,
          turn: turn,
          tone: tone,
          body: shape.w >= 3
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(hm.format(next.from), style: t.figureL.copyWith(color: tint?.text)),
                    const SizedBox(width: Gap.l),
                    Expanded(child: _what(context, name, where, tint?.text)),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _Figure(Text(hm.format(next.from), style: t.figureL.copyWith(color: tint?.text))),
                    const SizedBox(height: Gap.xs),
                    _what(context, name, where, tint?.text),
                  ],
                ),
        );

    final later = events.skip(1).toList();
    if (extent.w < 3 || extent.h == 2 || later.isEmpty) return nextBlock(extent);

    // 高块：第一件占两格高，其余的排在下面的白底里。
    final cell = TileCell.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: 2 * cell + tileGap, child: nextBlock(TileExtent(extent.w, 2))),
        const SizedBox(height: tileGap),
        Expanded(
          child: TileFrame(
            extent: TileExtent(extent.w, extent.h - 2),
            label: l10n.tileLater,
            rows: [
              for (final e in later)
                _Row(
                  lead: hm.format(e.from),
                  text: [_name(e, courses), if (e.location.isNotEmpty) e.location].join(' · '),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 事件名加一行地点。
  Widget _what(BuildContext context, String name, String where, Color? color) {
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.rowTitle.copyWith(fontWeight: FontWeight.w600, color: color)),
        if (where.isNotEmpty)
          Text(where,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.rowMeta.copyWith(color: color?.withValues(alpha: 0.78))),
      ],
    );
  }

  Widget _ahead(BuildContext context, ScheduleOutlook o, ScheduleDay day,
      Map<String, ({String course, int tint})> courses) {
    final l10n = L10n.of(context);
    final locale = Localizations.localeOf(context).toString();
    final today = DateTime.now();
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    final weekday = DateFormat.E(locale).format(day.day);
    final dayName = day.day == tomorrow
        ? l10n.tileTomorrow
        : o.nextWeek
            ? l10n.tileNextWeekday(weekday)
            : weekday;
    final dayMeta = l10n.tileDayMeta(
        dayName, day.day == tomorrow ? weekday : DateFormat.MMMd(locale).format(day.day));
    final done = o.nextWeek ? l10n.tileWeekDone : l10n.tileTodayDone;
    // 宽的写「今天的安排已结束」加是哪天；两格宽放不下，标签直接写是哪天。
    final wide = extent.w >= 3 || extent.h == 1;
    return _events(
      context,
      [for (final e in day.events) if (!e.allDay) e],
      courses,
      label: wide ? done : dayName,
      meta: (shape) => wide ? dayMeta : null,
      rowPrefix: extent.h == 1 && extent.w < 4 ? dayName : null,
      tinted: false,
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
    final t = context.type;
    final label = l10n.bookingMine;
    final records = ref.watch(myReservationsProvider);
    // 点了去哪随有没有预约而变，层级不变：里面的主体才能交替过去。
    Widget face(Widget child, {VoidCallback? onTap}) =>
        TileTap(onTap: onTap ?? TileTap.of(context), child: child);
    if (!records.showsValue) {
      return face(tileState(
        value: records,
        onRetry: () => ref.invalidate(myReservationsProvider),
        extent: extent,
        label: label,
      ));
    }
    final upcoming = upcomingReservations(records.requireValue);
    if (upcoming.isEmpty) {
      // 没有要去的：磁贴留在原处，变成订一间的入口。
      return face(
        onTap: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => AppPages.booking(const BookingPage()))),
        TileFrame(
          extent: extent,
          label: label,
          body: extent.h == 1
              ? _Line(
                  text: l10n.tileNoReservations,
                  dim: true,
                  trailing: Text(l10n.tileGoBook, style: t.action))
              : _Note(l10n.tileNoReservations, action: l10n.tileGoBook, extent: extent),
        ),
      );
    }
    String day(bool tomorrow) => tomorrow ? l10n.tileTomorrow : l10n.tileToday;
    final (first, tomorrow) = upcoming.first;
    final more = upcoming.length > 1 ? l10n.tileReservationsMore(upcoming.length - 1) : null;

    if (extent.h == 1) {
      return face(TileFrame(
        extent: extent,
        label: label,
        meta: more,
        body: _Line(
          lead: tomorrow ? '${day(true)} ${clockText(first.from)}' : clockText(first.from),
          text: first.roomName,
        ),
      ));
    }
    if (extent.w < 3) {
      return face(TileFrame(
        extent: extent,
        label: label,
        meta: day(tomorrow),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Figure(Text(clockText(first.from), style: t.figureL)),
            const SizedBox(height: Gap.xs),
            Text(first.roomName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
          ],
        ),
      ));
    }
    return face(TileFrame(
      extent: extent,
      label: label,
      rows: [
          for (final (Reservation r, bool tomorrow) in upcoming)
            _Row(lead: clockText(r.from), text: r.roomName, trailing: day(tomorrow)),
        ],
    ));
  }
}

// ---------------------------------------------------------------------------
// 余额、电量、空闲教室：一个数
// ---------------------------------------------------------------------------

/// 一个数的磁贴：标签，贴底一个数，高了再加一行细节。
Widget _figureTile(
  BuildContext context, {
  required TileExtent extent,
  required String label,
  String? meta,
  required Widget Function(TextStyle style) figure,
  String? detail,
  Color? color,
  Color? foreground,
}) {
  final t = context.type;
  final style = tileFigure(context, extent).copyWith(color: foreground);
  return TileFrame(
    extent: extent,
    label: label,
    meta: meta,
    color: color,
    foreground: foreground,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _Figure(figure(style)),
        // 高两格以上一律留出细节这一行，没有细节也留：并排的两块大数才对得齐。
        if (extent.h >= 2)
          // 晚一步取到的（本月支出）淡进来。
          RucSwitcher(
            alignment: Alignment.topLeft,
            child: Text(detail ?? '',
                key: ValueKey(detail == null),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.rowMeta.copyWith(color: foreground?.withValues(alpha: 0.78))),
          ),
      ],
    ),
  );
}

class BalanceTile extends ConsumerWidget {
  const BalanceTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final label = extent.single ? l10n.tileBalanceShort : l10n.cardBalance;
    final account = ref.watch(cardAccountProvider);
    if (!account.showsValue) {
      return tileState(
        value: account,
        onRetry: () => ref.invalidate(cardAccountProvider),
        extent: extent,
        label: label,
        color: c.cardSurface,
        foreground: c.onCardSurface,
      );
    }
    // 本月支出写在余额下面那行，与校园卡页、账单页是同一个数。一行高的地方不够，不写。
    final spent = extent.h >= 2 ? ref.watch(monthlyBillProvider(billMonthKey(thisMonth()))).value?.total : null;
    return _figureTile(
      context,
      extent: extent,
      label: label,
      detail: spent == null ? null : l10n.tileMonthSpent(yuanSign(-spent)),
      color: c.cardSurface,
      foreground: c.onCardSurface,
      figure: (style) => RucNumberText(yuanSign(account.requireValue.balance), style: style),
    );
  }
}

class PowerTile extends ConsumerWidget {
  const PowerTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final label = extent.single ? l10n.tilePowerShort : l10n.cardElectricity;
    final power = ref.watch(dormPowerProvider);
    if (!power.showsValue) {
      return tileState(
        value: power,
        onRetry: () => ref.invalidate(dormPowerProvider),
        extent: extent,
        label: label,
      );
    }
    final p = power.requireValue;
    final reading = p.power;
    if (reading == null) {
      // 还没选宿舍：点磁贴本身就是去电费页选。
      return TileFrame(
        extent: extent,
        label: label,
        body: extent.single
            ? _Note(null, action: l10n.tileChooseDormShort, extent: extent)
            : _Note(l10n.tileNoDorm, action: l10n.tileChooseDorm, extent: extent),
      );
    }
    return _figureTile(
      context,
      extent: extent,
      label: label,
      detail: switch (p.dorm) {
        final dorm? => dormLabel(dorm),
        null => null,
      },
      figure: (style) => RucNumberText(
        kwh(reading.kwh),
        style: style,
        suffix: extent.single ? null : ' ${l10n.unitKwh}',
        suffixStyle: context.type.unit,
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
    final label = extent.single ? l10n.tileFreeRoomsShort : l10n.freeRoomsTitle;
    final now = ref.watch(freeRoomsNowProvider);
    if (!now.showsValue) {
      return tileState(
        value: now,
        onRetry: () => ref.invalidate(freeRoomsNowProvider),
        extent: extent,
        label: label,
      );
    }
    final n = now.requireValue;
    if (n == null) {
      return TileFrame(
        extent: extent,
        label: label,
        body: _Note(
            extent.single ? l10n.tileFreeRoomsClosedShort : l10n.tileFreeRoomsClosed,
            extent: extent),
      );
    }
    String clock(Duration d) =>
        '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}';
    final building = TileConfigScope.of(context).pick(buildingOption);
    if (building != buildingOption.initial) {
      // 只看一栋楼：这栋楼此刻空几间。查不到这栋楼（这个时段没开放）就直说，不悄悄
      // 换成全部楼的数。
      final b = n.buildings.where((b) => b.id == building).firstOrNull;
      if (b == null) {
        return TileFrame(extent: extent, label: label, body: _Note(l10n.tileBuildingMissing, extent: extent));
      }
      return _figureTile(
        context,
        extent: extent,
        label: b.name,
        figure: (style) => RucNumberText('${b.free}', style: style),
        detail: [
          l10n.tileBuildingTotal(b.total),
          if (extent.w >= 3) l10n.freeRoomsPeriod(clock(n.period.from), clock(n.period.to)),
        ].join(' · '),
      );
    }
    return _figureTile(
      context,
      extent: extent,
      label: label,
      meta: extent.w >= 4 ? l10n.tileFreeRoomsBest(n.best.name, n.best.free) : null,
      detail: [
        l10n.freeRoomsPeriod(clock(n.period.from), clock(n.period.to)),
        if (extent.w >= 3) n.period.name,
      ].join(' · '),
      figure: (style) => RucNumberText('${n.total}', style: style),
    );
  }
}

// ---------------------------------------------------------------------------
// 场馆人流
// ---------------------------------------------------------------------------

/// 装了闸机的场地此刻在馆几人。一两格看选中的那一处；宽的并排三处，选中的在前。
class TrafficTile extends ConsumerWidget {
  const TrafficTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final chosen = int.parse(TileConfigScope.of(context).choice(trafficSiteOption));
    final site = trafficSites.firstWhere((s) => s.id == chosen);
    final state = ref.watch(venueTrafficProvider);
    if (!state.showsValue) {
      return tileState(
        value: state,
        onRetry: () => ref.invalidate(venueTrafficProvider),
        extent: extent,
        label: extent.wide ? l10n.tileTraffic : site.name,
      );
    }
    final all = state.requireValue;
    String count(SiteTraffic s) => s.inside == null ? '—' : '${s.inside}';

    if (extent.wide) {
      final shown = [
        all.firstWhere((s) => s.site.id == chosen),
        ...all.where((s) => s.site.id != chosen),
      ].take(3);
      return TileFrame(
        extent: extent,
        label: l10n.tileTraffic,
        meta: l10n.sportsInside,
        body: Row(
          children: [
            for (final s in shown)
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RucNumberText(count(s), style: tileFigure(context, extent)),
                    Text(s.site.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.rowMeta.copyWith(color: c.textSecondary)),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    final traffic = all.firstWhere((s) => s.site.id == chosen);
    return _figureTile(
      context,
      extent: extent,
      label: site.name,
      figure: (style) => RucNumberText(
        count(traffic),
        style: style,
        suffix: traffic.inside != null && extent.w >= 2 ? ' ${l10n.sportsPeopleUnit}' : null,
        suffixStyle: t.unit,
      ),
      detail: traffic.today == null ? l10n.sportsNoEntriesToday : l10n.sportsTodayEntries(traffic.today!),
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
    final t = context.type;
    final label = l10n.cardNotices;
    final state = ref.watch(noticePreviewProvider);
    if (!state.showsValue) {
      return tileState(
        value: state,
        onRetry: () => ref.invalidate(noticePreviewProvider),
        extent: extent,
        label: label,
      );
    }
    final unreadOnly = TileConfigScope.of(context).flag(unreadOnlyOption);
    final all = state.requireValue.items;
    final items = unreadOnly ? [for (final n in all) if (!n.read) n] : all;
    if (items.isEmpty) {
      return TileFrame(
        extent: extent,
        label: label,
        body: _Note(unreadOnly ? l10n.tileNoUnread : l10n.noticesEmpty, extent: extent),
      );
    }
    final unread = all.where((n) => !n.read).length;
    final meta = unread > 0 ? l10n.tileNoticesUnread(unread) : null;
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: meta,
        body: Text(items.first.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.rowTitle.copyWith(fontWeight: items.first.read ? null : FontWeight.w600)),
      );
    }
    return TileFrame(
      extent: extent,
      label: label,
      meta: meta,
      rows: [
          for (final n in items)
            _Row(
              text: n.title,
              trailing: formatMomentShort(l10n, n.publishedAt),
              marked: !n.read,
              onTap: () => openNotice(context, n),
            ),
        ],
    );
  }
}

// ---------------------------------------------------------------------------
// 考试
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
      return tileState(
        value: exams,
        onRetry: () => ref.invalidate(examsProvider),
        extent: extent,
        label: l10n.tileNextExam,
      );
    }
    final all = [for (final (_, list) in exams.requireValue) ...list];
    if (all.isEmpty) {
      return TileFrame(
          extent: extent, label: l10n.examsTitle, body: _Note(l10n.examsEmpty, extent: extent));
    }
    final count = l10n.tileExamsCount(all.length);
    // 按时间排好的，第一场还没过去的就是下一场。
    final now = DateTime.now();
    final first = all
        .where((e) => switch (e.slot) { final s? => s.day.add(s.to).isAfter(now), null => true })
        .firstOrNull;
    if (first == null) {
      return TileFrame(
          extent: extent, label: l10n.examsTitle, meta: count, body: _Note(l10n.tileExamsDone, extent: extent));
    }
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: l10n.tileNextExam,
        meta: count,
        body: _Line(
          text: first.course,
          trailing: Text(examTimeText(l10n, first), style: t.rowMeta),
        ),
      );
    }
    if (extent.w >= 3) {
      return TileFrame(
        extent: extent,
        label: l10n.examsTitle,
        meta: count,
        rows: [
            for (final e in all) _Row(text: e.course, trailing: examTimeText(l10n, e)),
          ],
      );
    }
    // 座位放在标签那一行：两格宽放在地点后面会被截掉，而考试当天最要紧的就是它。
    return TileFrame(
      extent: extent,
      label: l10n.tileNextExam,
      meta: switch (first.seat) {
        final seat? => l10n.examsSeat(seat),
        null => null,
      },
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _Figure(Text(examTimeText(l10n, first), style: t.figureM)),
          const SizedBox(height: Gap.xs),
          Text(first.course,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
          if (first.room case final room?)
            Text(room, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
        ],
      ),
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
    this.image,
  });

  final TileExtent extent;
  final IconData icon;
  final String label;

  /// 网上的图标（学校服务的）。给了就用它代替 [icon]；取不到时退回 [icon]。
  final Uri? image;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final big = extent.h >= 2 && extent.w >= 2;
    final glyph = DecoratedBox(
      decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.inner)),
      child: Padding(
        padding: EdgeInsets.all(big ? 10 : 8),
        child: Icon(icon, size: big ? 24 : 20, color: c.textPrimary),
      ),
    );
    final side = big ? 44.0 : 36.0;
    final mark = switch (image) {
      null => glyph,
      final Uri image => ClipRSuperellipse(
            borderRadius: BorderRadius.circular(Radii.inner),
            child: RucNetworkImage(
              image,
              width: side,
              height: side,
              // 图标取不到不影响用：退回通用图标。
              errorBuilder: (_, _, _) => glyph,
            ),
          ),
    };
    if (extent.single || extent.w == 1) {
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
    if (extent.h == 1) {
      return TileSurface(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l),
        child: Row(
          children: [
            mark,
            const SizedBox(width: Gap.m),
            Expanded(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 周次
// ---------------------------------------------------------------------------

/// 学期进度：第几周、下一个节点还有几天。数据见 [TermCalendar]。
///
/// 日期下那一行平时已经写了第几周，这块侧重学期还剩多少、离考试周和放假多远。
class WeekTile extends ConsumerWidget {
  const WeekTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final calendar = ref.watch(termCalendarProvider);
    if (!calendar.showsValue) {
      return tileState(
        value: calendar,
        onRetry: () => ref.invalidate(termCalendarProvider),
        extent: extent,
        label: l10n.tileWeek,
      );
    }
    final term = calendar.requireValue;
    final t = context.type;
    final locale = Localizations.localeOf(context).toString();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    // 学期名按开学的月份：九月前后开学是秋季，二三月是春季，其余是夏季学期。
    final month = term.termStart.month;
    final label = month >= 8
        ? l10n.tileTermAutumn
        : month <= 4
            ? l10n.tileTermSpring
            : l10n.tileTermSummer;
    final total = l10n.tileWeeksTotal(term.weekCount);
    final week = term.weekOf(today);
    final during = term.during(today);

    String nameOf(Milestone m) =>
        m.kind == MilestoneKind.termStart ? l10n.tileTermStarts : m.name;
    int daysTo(Milestone m) => m.start.difference(today).inDays;
    final upcoming = term.after(today);
    final next = switch (TileConfigScope.of(context).choice(countdownOption)) {
      'exams' => upcoming.where((m) => m.kind == MilestoneKind.exams).firstOrNull,
      'vacation' => upcoming
          .where((m) => m.kind == MilestoneKind.vacation || m.kind == MilestoneKind.holiday)
          .firstOrNull,
      _ => upcoming.firstOrNull,
    };
    final countdown = next == null ? null : l10n.tileCountdown(nameOf(next), daysTo(next));

    // 放假时没有第几周，大字写在放什么假。
    final big = week == null ? (during?.name ?? '') : l10n.tileWeekOrdinal(week);
    final small = week == null ? (during?.name ?? '') : '$week';

    // 「第 12 周」只有数字用数字字体，「第」「周」用正文字体、小一号，像「42.6 kWh」
    // 的单位：数字字体没有汉字，交给系统去补字形不保险。
    Widget fig(TextStyle style) {
      if (week == null) return _Figure(Text(big, style: style.copyWith(fontFamily: t.unit.fontFamily)));
      final digits = '$week';
      final at = big.indexOf(digits);
      final unit = t.unit.copyWith(color: style.color);
      return _Figure(Text.rich(TextSpan(children: [
        TextSpan(text: big.substring(0, at), style: unit),
        TextSpan(text: digits, style: style),
        TextSpan(text: big.substring(at + digits.length), style: unit),
      ])));
    }
    final strip = _WeekStrip(term: term, today: today);

    if (extent.single) {
      return TileFrame(extent: extent, label: label, body: fig(t.figureS));
    }
    if (extent.w == 1) {
      // 窄条竖着排，每行只放很短的东西：大字只写数，倒计时拆成两行。
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (extent.h >= 3 && next != null) ...[
              Text(nameOf(next), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
              Text(l10n.tileDays(daysTo(next)), style: t.figureS),
              const SizedBox(height: Gap.l),
            ],
            _Figure(Text(small, style: t.figureL)),
            if (week != null) Text(total, maxLines: 1, style: t.rowMeta),
          ],
        ),
      );
    }
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: total,
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            fig(t.figureS),
            const SizedBox(width: Gap.s + 1),
            if (extent.w >= 3 && countdown != null)
              Expanded(
                child: Text(countdown, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
              ),
          ],
        ),
      );
    }
    if (extent.w == 2 && extent.h == 2) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: total,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            fig(t.figureL),
            Text(countdown ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
          ],
        ),
      );
    }
    if (extent.h == 2) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: total,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                fig(t.figureL),
                const SizedBox(width: Gap.l),
                if (next != null)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(countdown!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
                        Text(l10n.tileFromDate(DateFormat.MMMd(locale).format(next.start)),
                            maxLines: 1, style: t.rowMeta),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: Gap.s),
            strip,
          ],
        ),
      );
    }
    // 高块：大字、周格，下面列出接下来的几个节点。
    final left = week == null ? null : term.weekCount - week;
    return TileFrame(
      extent: extent,
      label: label,
      meta: total,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              fig(t.figureL),
              if (left != null && extent.w >= 3) ...[
                const SizedBox(width: Gap.l),
                Text(l10n.tileWeeksLeft(left), style: t.rowMeta),
              ],
            ],
          ),
          const SizedBox(height: Gap.s),
          strip,
          const SizedBox(height: Gap.xs),
          for (final m in upcoming.take(extent.w >= 3 ? 3 : 2))
            _Row(
              lead: extent.w >= 3 ? DateFormat.Md(locale).format(m.start) : null,
              text: nameOf(m),
              trailing: l10n.tileDays(daysTo(m)),
            ),
        ],
      ),
    );
  }
}

/// 一格一周：过去的灰，本周深色，考试周斜着标出来。
class _WeekStrip extends StatelessWidget {
  const _WeekStrip({required this.term, required this.today});

  final TermCalendar term;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final current = term.weekOf(today);
    final exams = term.milestones.where((m) => m.kind == MilestoneKind.exams);
    bool isExam(int week) {
      final monday = term.termStart.add(Duration(days: (week - 1) * DateTime.daysPerWeek));
      final sunday = monday.add(const Duration(days: 6));
      return exams.any((m) => !m.start.isAfter(sunday) && !m.end.isBefore(monday));
    }

    return SizedBox(
      height: 8,
      // 拉满高度：格子是没有内容的色块，不拉就是零高、什么都看不见。
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var w = 1; w <= term.weekCount; w++) ...[
            if (w > 1) const SizedBox(width: 2),
            Expanded(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: rucShape(Radii.mark / 2),
                  color: w == current
                      ? c.textPrimary
                      : current != null && w < current
                          ? c.textTertiary.withValues(alpha: 0.55)
                          : isExam(w)
                              ? c.brand.withValues(alpha: 0.35)
                              : c.surfaceMuted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 最近消费
// ---------------------------------------------------------------------------

/// 钱刚花到哪了：本月流水里的支出，新的在前。与余额磁贴用同一份本月流水。
class SpendingTile extends ConsumerWidget {
  const SpendingTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final label = extent.single || extent.w == 1 ? l10n.tileSpendingShort : l10n.tileSpending;
    final trades = ref.watch(monthTradesProvider((thisMonth(), TradeKind.all)));
    if (!trades.showsValue) {
      return tileState(
        value: trades,
        onRetry: () => ref.invalidate(monthTradesProvider),
        extent: extent,
        label: label,
      );
    }
    final topUps = TileConfigScope.of(context).flag(includeTopUpsOption);
    final spent = [
      for (final trade in trades.requireValue)
        if (trade.amount < 0 || topUps) trade,
    ]..sort((a, b) => b.at.compareTo(a.at));
    if (spent.isEmpty) {
      return TileFrame(extent: extent, label: label, body: _Note(l10n.tileNoSpending, extent: extent));
    }
    final last = spent.first;
    final when = formatMomentShort(l10n, last.at);
    final now = DateTime.now();
    final today = [
      for (final trade in spent)
        if (trade.amount < 0 && trade.at.year == now.year && trade.at.month == now.month && trade.at.day == now.day)
          trade,
    ];
    final todayMeta = today.isEmpty
        ? null
        : l10n.tileSpendingToday(today.length, yuanSign(today.fold(0, (sum, trade) => sum + trade.amount)));

    if (extent.single) {
      return TileFrame(extent: extent, label: label, body: _Figure(Text(yuanSign(last.amount), style: t.figureS)));
    }
    if (extent.w == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(last.merchant, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.rowMeta),
            Text(when, maxLines: 1, style: t.rowMeta),
            const SizedBox(height: Gap.xs),
            _Figure(Text(yuanSign(last.amount), style: t.figureS)),
          ],
        ),
      );
    }
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: extent.w >= 4 ? todayMeta : null,
        body: _Line(
          lead: yuanSign(last.amount),
          text: last.merchant,
          trailing: extent.w >= 4 ? Text(when, style: t.rowMeta) : null,
        ),
      );
    }
    if (extent.w == 2 && extent.h == 2) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: when,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Figure(Text(yuanSign(last.amount), style: t.figureL)),
            Text(last.merchant, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
          ],
        ),
      );
    }
    // 清单：宽的带上时刻；两格宽放不下，只写地点与金额。
    return TileFrame(
      extent: extent,
      label: label,
      meta: extent.w >= 4 ? todayMeta : null,
      rows: [
        for (final trade in spent)
          _Row(
            lead: extent.w >= 3 ? formatMomentShort(l10n, trade.at) : null,
            text: trade.merchant,
            trailing: yuanSign(trade.amount),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 本周课表
// ---------------------------------------------------------------------------

/// 这一周每天有几节、哪天最满。数据见 [weekScheduleProvider]。
///
/// 只数有时刻的日程（课和自己加的事），整天的校历条目不算。
class WeekClassesTile extends ConsumerWidget {
  const WeekClassesTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final label = extent.single || extent.w == 1 ? l10n.tileWeekShort : l10n.tileWeekClasses;
    final week = ref.watch(weekScheduleProvider);
    if (!week.showsValue) {
      return tileState(
        value: week,
        onRetry: () => ref.invalidate(weekScheduleProvider),
        extent: extent,
        label: label,
      );
    }
    final locale = Localizations.localeOf(context).toString();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = [
      for (final d in week.requireValue)
        (day: d.day, events: [for (final e in d.events) if (!e.allDay) e]),
    ];
    final total = days.fold(0, (sum, d) => sum + d.events.length);
    final meta = l10n.tileClassCount(total);
    final most = days.fold(0, (m, d) => d.events.length > m ? d.events.length : m);

    if (extent.single) {
      return TileFrame(extent: extent, label: label, body: _Figure(Text(meta, style: t.figureS)));
    }

    // 七根条：高低是那天有几节，今天深色，过去的天淡。
    Widget bars({required bool letters, required bool counts}) => Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final (i, d) in days.indexed) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (counts)
                      Text(d.events.isEmpty ? '' : '${d.events.length}',
                          style: t.rowMeta.copyWith(
                              color: d.day == today ? c.textPrimary : null,
                              fontWeight: d.day == today ? FontWeight.w700 : null)),
                    Container(
                      // 最满的那天顶满，没课的留一道细线，表示这天在。
                      height: most == 0
                          ? 3
                          : 3 + ((extent.h >= 2 ? 40.0 : 22.0) - 3) * d.events.length / most,
                      decoration: ShapeDecoration(
                        shape: rucShape(Radii.mark / 2),
                        color: d.day == today
                            ? c.textPrimary
                            : d.day.isBefore(today)
                                ? c.textTertiary.withValues(alpha: 0.35)
                                : c.textTertiary.withValues(alpha: 0.7),
                      ),
                    ),
                    if (letters) ...[
                      const SizedBox(height: 4),
                      Text(DateFormat('EEEEE', locale).format(d.day),
                          style: t.rowMeta.copyWith(
                              color: d.day == today ? c.textPrimary : null,
                              fontWeight: d.day == today ? FontWeight.w700 : null)),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );

    if (extent.w == 1) {
      // 窄条：一天一行，「一 2」，今天加粗。
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (extent.h >= 3)
              for (final d in days)
                Row(
                  children: [
                    Text(DateFormat('EEEEE', locale).format(d.day),
                        style: t.rowMeta.copyWith(fontWeight: d.day == today ? FontWeight.w700 : null,
                            color: d.day == today ? c.textPrimary : null)),
                    const Spacer(),
                    Text(d.events.isEmpty ? '–' : '${d.events.length}',
                        style: t.rowMeta.copyWith(fontWeight: d.day == today ? FontWeight.w700 : null,
                            color: d.day == today ? c.textPrimary : null)),
                  ],
                )
            else ...[
              _Figure(Text('$total', style: t.figureL)),
              Text(l10n.tileClassUnit, style: t.rowMeta),
            ],
          ],
        ),
      );
    }
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: meta,
        body: SizedBox(height: 22, child: bars(letters: false, counts: false)),
      );
    }
    if (extent.h == 2) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: meta,
        body: bars(letters: true, counts: extent.w >= 3),
      );
    }
    // 高块：一天一行，写这天有哪些课。只列有课的天和今天，过去的淡下去：
    // 只列今天以后的话，到了周末就只剩两行「没有课」。
    final courses = ref.watch(scheduleCoursesProvider).value ?? const {};
    return TileFrame(
      extent: extent,
      label: label,
      meta: meta,
      rows: [
        for (final d in days)
          if (d.events.isNotEmpty || d.day == today)
            _Row(
              lead: DateFormat.E(locale).format(d.day),
              text: d.events.isEmpty
                  ? l10n.tileNoClasses
                  : d.events.map((e) => courses[e.title]?.course ?? e.title).join('、'),
              // 两格宽放不下节数，让给课名。
              trailing: d.events.isEmpty || extent.w < 3 ? null : l10n.tileClassCount(d.events.length),
              dim: d.day.isBefore(today),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 学校服务的快捷方式
// ---------------------------------------------------------------------------

/// 服务页「学校服务」里固定过来的一项：图标与名字取自服务清单，与快捷方式同样排。
class ServiceTile extends ConsumerWidget {
  const ServiceTile({super.key, required this.extent, required this.serviceId});

  final TileExtent extent;
  final int serviceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final apps = ref.watch(serviceAppsProvider);
    Widget face(Widget child) =>
        RucSwitcher(child: KeyedSubtree(key: ValueKey(child.runtimeType), child: child));
    if (!apps.showsValue) {
      return face(tileState(
        value: apps,
        onRetry: () => ref.invalidate(serviceAppsProvider),
        extent: extent,
        label: l10n.tileService,
      ));
    }
    final app = apps.requireValue.where((a) => a.id == serviceId).firstOrNull;
    if (app == null) {
      // 学校把这项撤下了：说清楚，留给人自己移除。
      return face(TileFrame(extent: extent, label: l10n.tileService, body: _Note(l10n.tileServiceGone, extent: extent)));
    }
    return face(IconTile(extent: extent, icon: Icons.public_rounded, label: app.name, image: app.icon));
  }
}

// ---------------------------------------------------------------------------
// 新成绩
// ---------------------------------------------------------------------------

/// 打开成绩页以来新出的成绩，见 [newGradesProvider]。
///
/// 一年里只有出分那几周有内容，适合叠在别的磁贴下面：有新出分时进入「注意」，
/// 智能叠放自动翻上来。分数默认不写在这里（「今天」页常被旁人看到），只写课名。
class NewGradesTile extends ConsumerWidget {
  const NewGradesTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final label = l10n.tileNewGrades;
    final changes = ref.watch(newGradesProvider);
    if (!changes.showsValue) {
      return tileState(
        value: changes,
        onRetry: () => ref.invalidate(gradeRecordsProvider),
        extent: extent,
        label: label,
      );
    }
    final fresh = changes.requireValue.all;
    if (fresh.isEmpty) {
      return TileFrame(extent: extent, label: label, body: _Note(l10n.tileNoNewGrades, extent: extent));
    }
    // 与建议里的新成绩卡共用一项，在设置 › 今天里改。
    final showScores = ref.watch(todaySettingsProvider.select((s) => s.showScores));
    final count = l10n.tileCourseCount(fresh.length);
    final names = fresh.map((g) => showScores ? '${g.course} ${g.score}' : g.course).join('、');
    if (extent.single) {
      return TileFrame(extent: extent, label: label, body: _Figure(Text(count, style: t.figureS)));
    }
    if (extent.w == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (extent.h >= 3) Text(names, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.rowMeta),
            _Figure(Text('${fresh.length}', style: t.figureL)),
            Text(l10n.tileGradesOut, style: t.rowMeta),
          ],
        ),
      );
    }
    if (extent.h == 1) {
      return TileFrame(extent: extent, label: label, body: _Line(lead: count, text: names));
    }
    if (extent.w == 2 && extent.h == 2) {
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Figure(FigureWithUnit(figure: '${fresh.length}', unit: l10n.tileGradesOutUnit, style: t.figureL)),
            Text(names, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
          ],
        ),
      );
    }
    return TileFrame(
      extent: extent,
      label: label,
      meta: count,
      rows: [
        for (final g in fresh) _Row(text: g.course, trailing: showScores ? g.score : l10n.tileGradesOut),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 我的申请
// ---------------------------------------------------------------------------

/// 办理中的申请，与上次看过以来有了结果的申请，见 [hallUpdatesProvider]。
///
/// 有了结果（通过、驳回、走到下一环节）的排在前面并标出来，磁贴进入「注意」；
/// 平时只列办理中的。全办完、也没有新结果时只写一句「暂无」。
class ApplicationsTile extends ConsumerWidget {
  const ApplicationsTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final label = l10n.hallApplications;
    final updates = ref.watch(hallUpdatesProvider);
    if (!updates.showsValue) {
      return tileState(
        value: updates,
        onRetry: () => ref.invalidate(hallApplicationsProvider),
        extent: extent,
        label: label,
      );
    }
    final updated = updates.requireValue;
    final updatedKeys = {for (final a in updated) a.watchKey};
    final items = [
      ...updated,
      for (final a in ref.watch(hallApplicationsProvider).requireValue)
        if (a.ongoing && !updatedKeys.contains(a.watchKey)) a,
    ];
    if (items.isEmpty) {
      return TileFrame(extent: extent, label: label, body: _Note(l10n.tileHallNoOngoing, extent: extent));
    }
    String state(HallApplication a) => a.ongoing ? (a.node ?? a.statusText) : a.statusText;
    final count = l10n.hallCount(items.length);
    if (extent.single) {
      return TileFrame(extent: extent, label: label, body: _Figure(Text(count, style: t.figureS)));
    }
    if (extent.w == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Figure(Text('${items.length}', style: t.figureL)),
            Text(state(items.first), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
          ],
        ),
      );
    }
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        body: items.length == 1
            ? _Line(text: items.first.name, trailing: Text(state(items.first), style: t.rowMeta))
            : _Line(lead: count, text: items.map((a) => a.name).join('、')),
      );
    }
    return TileFrame(
      extent: extent,
      label: label,
      meta: count,
      rows: [
        for (final a in items)
          _Row(text: a.name, trailing: state(a), marked: updatedKeys.contains(a.watchKey)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 待办
// ---------------------------------------------------------------------------

/// 最先截止的几件待办，见 [agendaTodosProvider]。
class TodosTile extends ConsumerWidget {
  const TodosTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final label = l10n.todosTitle;
    final book = ref.watch(agendaBookProvider);
    if (!book.showsValue) {
      return tileState(value: book, onRetry: () => ref.invalidate(agendaBookProvider), extent: extent, label: label);
    }
    final todos = ref.watch(agendaTodosProvider).open;
    if (todos.isEmpty) {
      return TileFrame(extent: extent, label: label, body: _Note(l10n.todosEmpty, extent: extent));
    }
    final now = DateTime.now();
    String? due(AgendaTodo todo) => todo.lapsed ? l10n.courseOverdue : dueText(l10n, todo.due, now, short: true);
    if (extent.h == 1) {
      final first = todos.first;
      return TileFrame(
        extent: extent,
        label: label,
        body: _Line(
          text: first.title,
          trailing: extent.w < 4 || due(first) == null
              ? null
              : Text(due(first)!, style: context.type.rowMeta.copyWith(color: todoDueColor(c, first, now))),
        ),
      );
    }
    return TileFrame(
      extent: extent,
      label: label,
      rows: [
        for (final todo in todos)
          _Row(
            text: todo.title,
            trailing: extent.w < 4 ? null : due(todo),
            trailingColor: todoDueColor(c, todo, now),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 评教
// ---------------------------------------------------------------------------

/// 开着的评教批次里还没提交的课，见 [evaluationReminderProvider]。
///
/// 一年里只有期末那三周有事：平时一句「暂无待评课程」，适合叠在别的磁贴下面，
/// 有事时进入「注意」，智能叠放自动翻上来。
class EvaluationTile extends ConsumerWidget {
  const EvaluationTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final label = l10n.evaluationTitle;
    final value = ref.watch(evaluationReminderProvider);
    if (!value.showsValue) {
      return tileState(
        value: value,
        onRetry: () => ref.invalidate(evaluationBatchesProvider),
        extent: extent,
        label: label,
      );
    }
    final reminder = value.requireValue;
    if (reminder == null) {
      return TileFrame(extent: extent, label: label, body: _Note(l10n.tileEvaluationNone, extent: extent));
    }
    final pending = reminder.pending;
    final days = evaluationDaysText(l10n, reminder.batch.daysLeft(DateTime.now()));
    final count = l10n.tileCourseCount(pending.length);
    if (extent.single) {
      return TileFrame(extent: extent, label: label, body: _Figure(Text(count, style: t.figureS)));
    }
    if (extent.w == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Figure(Text('${pending.length}', style: t.figureL)),
            Text(days, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
          ],
        ),
      );
    }
    if (extent.h == 1) {
      return TileFrame(
        extent: extent,
        label: label,
        meta: days,
        body: _Line(lead: count, text: pending.map((c) => c.name).join('、')),
      );
    }
    if (extent.w == 2 && extent.h == 2) {
      return _figureTile(
        context,
        extent: extent,
        label: label,
        detail: days,
        figure: (style) =>
            FigureWithUnit(figure: '${pending.length}', unit: l10n.evaluationPendingUnit, style: style),
      );
    }
    return TileFrame(
      extent: extent,
      label: label,
      meta: '$days · ${l10n.evaluationPendingCount(pending.length)}',
      rows: [
        for (final c in pending)
          _Row(
            text: c.name,
            trailing: c.saved ? l10n.evaluationSectionSaved : l10n.evaluationSectionUnsaved,
          ),
      ],
    );
  }
}
