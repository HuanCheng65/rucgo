/// 「今天」页日期下面的「此刻」：有始有终、到点要做的事，一件一张卡，横着排。
///
/// 有事才出现（展开），没事时页面与没有它一样。放什么：
///
/// - 下一节课：一小时内，十分钟内紧急。
/// - 今天的预约：开始前半小时内（含进行中）紧急。
/// - 评教：整个评教期都在，最后三天紧急。
/// - 今天、明天的考试：一小时内（含进行中）紧急。
/// - 办事大厅的申请有了结果：打开「我的申请」就不再说。
/// - 余额、电量低到紧急。
/// - 今天、明天的访客：开始前半小时内（含进行中）紧急；第一行带状态。
/// - 报修：处理中的一直在；有了结果的，打开报修页就不再说。第一行带状态。
///
/// **一件事只在一处出现：**放了对应磁贴的由磁贴自己说，这里不重复。评教例外，放没
/// 放评教磁贴都在这里说。
///
/// 设置 › 今天里能整个关掉，也能按类关（见 [TodaySettings]）；关掉的类不看也不取。
/// 长按一张卡：「不再显示」这一类，或进设置。
///
/// **取数的规矩**（见 `state/sources.dart`）：替没放的磁贴说的那几样（课、预约、考试、
/// 申请、余额、电量）只看手上已有的，不为此刻发请求，也不订阅（订阅了，过期以后回到
/// 页面时会因为此刻而重取）。手上的东西多新才算数：课 12 小时（下一节按此刻现算）、
/// 预约 15 分钟、考试 6 小时、申请 1 小时、余额与电量 3 小时（变化慢，旧值仍可信）。
/// 评教照常去取；考试只在考试周前后去取（见 [examsDue]）；访客只对用过的人取，报修
/// 只对在 App 里提交过的人取。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../state/academic.dart';
import '../../state/booking.dart';
import '../../state/evaluation.dart';
import '../../state/grade_watch.dart';
import '../../state/hall.dart';
import '../../state/identity.dart';
import '../../state/location.dart';
import '../../state/places.dart';
import '../../state/portal.dart';
import '../../state/repair.dart';
import '../../state/smartcard.dart';
import '../../state/sources.dart';
import '../../state/term_calendar.dart';
import '../../state/today_settings.dart';
import '../../state/today_tiles.dart';
import '../../state/visitor.dart';
import '../../systems/portal/identity.dart';
import '../../systems/undergraduate/exams.dart';
import '../../systems/visitor/visitor.dart';
import '../booking/room_timeline.dart';
import '../card/card_format.dart';
import '../repair/repair_common.dart';
import '../repair/repair_detail_page.dart';
import '../settings/today_settings_page.dart';
import '../../systems/repair/repair.dart';
import '../visitor/visitor_page.dart' show VisitorPage, visitorStatusText;
import 'minute_clock.dart';
import 'tiles/tile_contents.dart' show tileGap;
import 'tiles/tile_levels.dart';
import 'tiles/tile_options.dart';
import 'tiles/tile_specs.dart';
import 'tiles/tile_surface.dart';
import 'upcoming_reservations.dart';

/// 此刻里的一件事。
class NowItem {
  const NowItem({
    required this.key,
    required this.kind,
    required this.icon,
    required this.line,
    required this.title,
    required this.open,
    required this.refresh,
    this.status,
    this.after,
    this.urgent = false,
    this.at,
  });

  /// 认人用：同一件事前后两次画出来是同一张卡。
  final String key;

  /// 哪一类，设置里按类开关。
  final NowKind kind;
  final IconData icon;

  /// 第一行：是什么、什么时候，如「上课 · 8 分钟后」。有 [status] 时只写是什么（「访客」），
  /// 状态与时间跟在后面。
  final String line;

  /// 学校系统给的状态（「处理中」「正常」），在第一行里用强调色标出来。
  final String? status;

  /// 状态后面再跟的一段（「明天 14:00」），没有就不写。
  final String? after;

  /// 第二行，卡的主角：如「网络与通信 · 立德807」。
  final String title;

  /// 紧急：整张反色，排在最前。
  final bool urgent;

  /// 按它排先后；没有具体时刻的（有了结果、余额低）排在有时刻的后面。
  final DateTime? at;

  final Future<void> Function(BuildContext context, TodayNav nav) open;

  /// 下拉刷新时重取什么：这件事背后的源。
  final TileRefresh refresh;
}

/// 课、考试在手上的数据多久以内还算数。
const _scheduleWithin = Duration(hours: 12);

/// 余额、电量在手上的数据多久以内还算数：变化慢，比新鲜期放宽。
const _slowWithin = Duration(hours: 3);

/// 此刻要说的事，紧急的在前，其余按时间。[watch] 给要为此刻去取的源（评教、访客、
/// 报修）；其余只看一眼，见库的说明。
List<NowItem> nowItems(WidgetRef ref, L10n l10n, DateTime now) {
  final settings = ref.watch(todaySettingsProvider);
  if (!settings.nowOn) return [];
  final shows = settings.shows;
  final placed = {for (final s in ref.watch(todayTilesProvider)) ...s.members};
  // 手上的东西变了（取到了、失败了）、「看过的」前移了，就重新判断。
  ref.watch(sourceLedgerProvider);
  ref.watch(seenRevisionProvider);
  final ledger = ref.read(sourceLedgerProvider.notifier);
  T? peek<T>(FutureProvider<T> provider, {Duration? within}) =>
      ledger.inHand(provider, within: within) ? ref.read(provider).value : null;

  String line(String kind, String when) => l10n.nowLine(kind, when);
  String clock(DateTime at) => DateFormat.Hm().format(at);
  String until(DateTime start) {
    final minutes = start.difference(now).inMinutes;
    if (!start.isAfter(now)) return l10n.nowOngoing;
    return minutes < 1 ? l10n.nowStarting : l10n.nowInMinutes(minutes);
  }

  final today = DateTime(now.year, now.month, now.day);
  final tomorrow = today.add(const Duration(days: 1));
  final items = <NowItem>[];

  // 下一节课。课表磁贴自己会说。
  if (shows(NowKind.classes) && !placed.contains('schedule')) {
    final outlook = peek(scheduleOutlookProvider, within: _scheduleWithin);
    // 「今天剩下的」是取的时候算的，这里按此刻从当天的全部课里重新找。
    final todayDay = outlook?.days.where((d) => d.day == today).firstOrNull;
    final next = (todayDay?.events.where((e) => !e.allDay && e.from.isAfter(now)).toList()
          ?..sort((a, b) => a.from.compareTo(b.from)))
        ?.firstOrNull;
    if (next != null && next.from.difference(now) <= const Duration(hours: 1)) {
      final name = ref.read(scheduleCoursesProvider).value?[next.title]?.course ?? next.title;
      final walk = walkToRoom(ref.watch(hereOnOpenProvider).value, ref.watch(campusPlacesProvider).value, next.location);
      items.add(NowItem(
        key: 'class:${next.from}',
        kind: NowKind.classes,
        icon: Icons.schedule_rounded,
        line: line(l10n.nowClass, until(next.from)),
        after: walk == null ? null : l10n.nowWalk(walk),
        title: [name, if (next.location.isNotEmpty) next.location].join(' · '),
        urgent: next.from.difference(now) <= const Duration(minutes: 10),
        at: next.from,
        open: (_, nav) async => nav.openTimetable(),
        refresh: TileRefresh([scheduleOutlookProvider]),
      ));
    }
  }

  // 今天的预约。
  if (shows(NowKind.reservations) && !placed.contains('reservations')) {
    final records = peek(myReservationsProvider);
    for (final (r, isTomorrow) in upcomingReservations(records ?? const [], now: now)) {
      if (isTomorrow) continue;
      final start = r.date.add(r.from);
      final soon = start.difference(now) <= const Duration(minutes: 30);
      items.add(NowItem(
        key: 'reservation:${r.site.system.id.name}:${r.id}',
        kind: NowKind.reservations,
        icon: Icons.meeting_room_rounded,
        line: line(l10n.nowReservation,
            start.difference(now) <= const Duration(hours: 1) ? until(start) : clockText(r.from)),
        title: r.roomName,
        urgent: soon,
        at: start,
        open: builtinTile('reservations').open,
        refresh: builtinTile('reservations').refresh!(),
      ));
    }
  }

  // 评教：放没放磁贴都说。
  if (shows(NowKind.evaluation)) {
    if (ref.watch(evaluationReminderProvider).value case final reminder?) {
      final days = reminder.daysLeft(now);
      items.add(NowItem(
        key: 'evaluation:${reminder.batch.id}',
        kind: NowKind.evaluation,
        icon: Icons.rate_review_rounded,
        line: line(l10n.nowEvaluation, evaluationDaysText(l10n, days)),
        title: l10n.nowPending(reminder.pending.length),
        urgent: reminder.urgent(now),
        at: today.add(Duration(days: days + 1)),
        open: builtinTile('evaluation').open,
        refresh: builtinTile('evaluation').refresh!(),
      ));
    }
  }

  // 今天、明天的考试。考试周前后才去取，其余时候只看手上的。
  if (shows(NowKind.exams) && !placed.contains('exams')) {
    final batches = examsDue(ref, now)
        ? ref.watch(examsProvider).value
        : peek(examsProvider, within: Sources.exams.maxAge);
    for (final (batch, exams) in batches ?? const <(ExamBatch, List<Exam>)>[]) {
      for (final exam in exams) {
        final slot = exam.slot;
        if (slot == null || (slot.day != today && slot.day != tomorrow)) continue;
        final start = slot.day.add(slot.from);
        if (!slot.day.add(slot.to).isAfter(now)) continue;
        items.add(NowItem(
          key: 'exam:${batch.id}:${exam.className ?? exam.course}',
          kind: NowKind.exams,
          icon: Icons.edit_note_rounded,
          line: line(
              l10n.nowExam,
              !start.isAfter(now)
                  ? l10n.nowExamStarted
                  : start.difference(now) <= const Duration(hours: 1)
                  ? until(start)
                  : slot.day == today
                      ? l10n.nowToday(clock(start))
                      : l10n.nowTomorrow(clock(start))),
          title: [exam.course, ?exam.room].join(' · '),
          urgent: start.difference(now) <= const Duration(hours: 1),
          at: start,
          open: builtinTile('exams').open,
          refresh: builtinTile('exams').refresh!(),
        ));
      }
    }
  }

  // 办事大厅的申请有了结果。
  if (shows(NowKind.applications) && !placed.contains('applications')) {
    final applications = peek(hallApplicationsProvider, within: Sources.hallApplications.maxAge);
    if (applications != null) {
      for (final a in worthTelling(ref.read(hallSourceProvider).peek(applications, hallSeenCursor))) {
        items.add(NowItem(
          key: 'application:${a.instId}',
          kind: NowKind.applications,
          icon: Icons.assignment_turned_in_rounded,
          line: line(l10n.nowApplication, a.statusText),
          title: a.name,
          open: builtinTile('applications').open,
          refresh: TileRefresh([hallApplicationsProvider]),
        ));
      }
    }
  }

  // 余额、电量低到紧急。用磁贴的默认阈值判断。
  Watch read = ref.read;
  if (shows(NowKind.money) && !placed.contains('balance')) {
    final account = peek(cardAccountProvider, within: _slowWithin);
    if (account != null && balanceLevel(read, TileConfig.none) == TileLevel.urgent) {
      items.add(NowItem(
        key: 'balance',
        kind: NowKind.money,
        icon: Icons.account_balance_wallet_rounded,
        line: line(l10n.nowBalance, l10n.nowLow),
        title: yuanSign(account.balance),
        urgent: true,
        open: (_, nav) async => nav.openCard(),
        refresh: TileRefresh([cardAccountProvider]),
      ));
    }
  }
  if (shows(NowKind.money) && !placed.contains('power')) {
    final kwh = peek(dormPowerProvider, within: _slowWithin)?.power?.kwh;
    if (kwh != null && powerLevel(read, TileConfig.none) == TileLevel.urgent) {
      items.add(NowItem(
        key: 'power',
        kind: NowKind.money,
        icon: Icons.bolt_rounded,
        line: line(l10n.nowPower, l10n.nowLow),
        title: l10n.tileOptKwh(NumberFormat('0.#').format(kwh)),
        urgent: true,
        open: builtinTile('power').open,
        refresh: TileRefresh([dormPowerProvider]),
      ));
    }
  }

  // 今天、明天的访客：只对用过访客预约的人去取。
  if (shows(NowKind.visitors) && ref.watch(visitorUsedProvider)) {
    final bookings = ref.watch(visitorBookingsProvider).value ?? const <VisitorBooking>[];
    for (final b in bookings) {
      final day = DateTime(b.start.year, b.start.month, b.start.day);
      if (!b.status.upcoming || (day != today && day != tomorrow) || !b.end.isAfter(now)) continue;
      items.add(NowItem(
        key: 'visitor:${b.orderId}',
        kind: NowKind.visitors,
        icon: Icons.badge_rounded,
        line: l10n.nowVisitor,
        status: visitorStatusText(l10n, b.status),
        after: day == tomorrow
            ? l10n.nowTomorrow(clock(b.start))
            : b.start.difference(now) <= const Duration(hours: 1)
                ? until(b.start)
                : clock(b.start),
        title: b.name,
        urgent: b.start.difference(now) <= const Duration(minutes: 30),
        at: b.start,
        open: (context, _) =>
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AppPages.visitor(const VisitorPage()))),
        refresh: TileRefresh([visitorBookingsProvider]),
      ));
    }
  }

  // 报修：还在处理的，和上次在报修页看过以来有了结果的。只对在 App 里提交过报修的人
  // 去取。学校系统不给预计完成时间，第一行只写状态。
  if (shows(NowKind.repairs) && ref.watch(repairSubmittedProvider)) {
    final tickets = ref.watch(repairTicketsProvider).value;
    if (tickets != null) {
      final results = repairNews(ref.read(repairSourceProvider).peek(tickets, repairSeenCursor));
      for (final t in [
        for (final t in tickets)
          if (t.state == RepairState.processing) t,
        ...results,
      ]) {
        items.add(NowItem(
          key: 'repair:${t.processId}',
          kind: NowKind.repairs,
          icon: Icons.build_rounded,
          line: l10n.nowRepair,
          status: repairStateLabel(l10n, t.state),
          title: repairKindName(l10n, t.kind),
          open: (context, _) => Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => RepairDetailPage(ticket: t))),
          refresh: TileRefresh([repairTicketsProvider]),
        ));
      }
    }
  }

  // 紧急的在前；其余按时间，没有时刻的在后。排序是稳定的，同一档里保持上面的次序。
  int rank(NowItem i) => i.urgent ? 0 : (i.at == null ? 2 : 1);
  final order = {for (final (i, item) in items.indexed) item: i};
  return items
    ..sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      final at = switch ((a.at, b.at)) {
        (final x?, final y?) => x.compareTo(y),
        _ => 0,
      };
      return at != 0 ? at : order[a]!.compareTo(order[b]!);
    });
}

/// 考试快到了：本科身份，校历上的考试周还有 7 天以内开始，或者正在考试周。这时「今天」
/// 页才为考试去取数，见 [Sources.exams]。校历本来就在取（日期下那一行要用），这一问
/// 不花钱。
bool examsDue(WidgetRef ref, DateTime now) {
  if (ref.watch(accountProvider).value?.current.level != StudyLevel.undergraduate) return false;
  final term = ref.watch(termCalendarProvider).value;
  if (term == null) return false;
  final today = DateTime(now.year, now.month, now.day);
  final horizon = today.add(const Duration(days: 7));
  return term.milestones
      .any((m) => m.kind == MilestoneKind.exams && !m.end.isBefore(today) && !m.start.isAfter(horizon));
}

/// 此刻那一排卡。有事才展开，没事时不占地方。
class TodayNow extends ConsumerStatefulWidget {
  const TodayNow({super.key, required this.nav, required this.onShown});

  final TodayNav nav;

  /// 每画一次报一次此刻在说哪几件事（下拉刷新要重取它们背后的源）。
  final ValueChanged<List<NowItem>> onShown;

  /// 卡高。
  static const cardHeight = 64.0;

  /// 卡与卡之间。
  static const spacing = Gap.s;

  /// 不止一张时，每张比内容宽窄这么多，让右边露出下一张的一截。
  static const peek = 40.0;

  @override
  ConsumerState<TodayNow> createState() => _TodayNowState();
}

class _TodayNowState extends ConsumerState<TodayNow> {
  /// 「8 分钟后」随时间变，数据本身不变：仅在前台可见时每分钟重新算一次。
  late final _clock = ForegroundMinuteClock(() {
    if (mounted) setState(() {});
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock.syncVisibility(context);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = nowItems(ref, L10n.of(context), ref.watch(sourceClockProvider)());
    widget.onShown(items);
    return RucExpand(
      open: items.isNotEmpty,
      builder: (context) => Padding(
        padding: const EdgeInsets.only(bottom: tileGap),
        child: _Row(items: items, nav: widget.nav),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.items, required this.nav});

  final List<NowItem> items;
  final TodayNav nav;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final content = box.maxWidth - pageInset * 2;
        final single = items.length == 1;
        final width = single ? content : content - TodayNow.peek;
        return SizedBox(
          height: TodayNow.cardHeight,
          child: RucMenuFocus(
            child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            physics: single
                ? const NeverScrollableScrollPhysics()
                : _SnapPhysics(step: width + TodayNow.spacing),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: TodayNow.spacing),
              itemBuilder: (context, i) => SizedBox(
                key: ValueKey(items[i].key),
                width: width,
                child: _Card(item: items[i], nav: nav),
              ),
            ),
          ),
        );
      });
}

class _Card extends ConsumerWidget {
  const _Card({required this.item, required this.nav});

  final NowItem item;
  final TodayNav nav;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final name = nowKindName(l10n, item.kind);
    return RucLongPressMenu(
      semanticLabel: item.title,
      groups: () => [
        [
          RucMenuItem(
            label: l10n.todayMenuHideNow(name),
            onTap: () {
              unawaited(ref.read(todaySettingsProvider.notifier).setNowShown(item.kind, false));
              ScaffoldMessenger.of(context).showRucSnackBar(l10n.todaySnackHideNow(name), replace: true);
            },
          ),
        ],
        [
          RucMenuItem(
            label: l10n.todayMenuNowSettings,
            onTap: () => unawaited(TodaySettingsPage.open(context)),
          ),
        ],
      ],
      builder: (context, open) => _face(context, open),
    );
  }

  Widget _face(BuildContext context, VoidCallback openMenu) {
    Widget card = Builder(builder: (context) {
      final c = context.colors;
      final t = context.type;
      final darkSurface =
          ThemeData.estimateBrightnessForColor(c.surface) == Brightness.dark;
      return Semantics(
        button: true,
        child: RucPressScale(
          scale: 0.97,
          child: Material(
            color: c.surface,
            shape: rucShape(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              highlightColor: (darkSurface ? Colors.white : Colors.black)
                  .withValues(alpha: darkSurface ? 0.14 : 0.08),
              onTap: () => item.open(context, nav),
              onLongPress: openMenu,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.m + 2),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
                    child: Icon(item.icon, size: 18, color: c.textPrimary),
                  ),
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(
                          TextSpan(text: item.line, children: [
                            if (item.status case final status?) ...[
                              const TextSpan(text: ' · '),
                              // 状态用强调色：紧急的卡反色时取反色主题里的次级色，同原型。
                              TextSpan(
                                  text: status,
                                  style: TextStyle(
                                      color: item.urgent ? c.textSecondary : c.brand,
                                      fontWeight: FontWeight.w600)),
                            ],
                            if (item.after case final after?) TextSpan(text: ' · $after'),
                          ]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.cellTitle.copyWith(color: c.textSecondary),
                        ),
                        const SizedBox(height: 2),
                        Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.button),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      );
    });
    // 紧急的整张反色，同磁贴的紧急。
    if (item.urgent) {
      final inverse = context.colors.inverse;
      card = Theme(
        data: Theme.of(context).copyWith(extensions: [inverse, RucTypography.of(inverse)]),
        child: card,
      );
    }
    return card;
  }
}

/// 横着滑时停在每张卡的起点（留着页面边距）。最后一张停在右边对齐。
class _SnapPhysics extends ScrollPhysics {
  const _SnapPhysics({required this.step, super.parent});

  final double step;

  @override
  _SnapPhysics applyTo(ScrollPhysics? ancestor) => _SnapPhysics(step: step, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if ((velocity <= 0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    var page = position.pixels / step;
    if (velocity < -toleranceFor(position).velocity) {
      page -= 0.5;
    } else if (velocity > toleranceFor(position).velocity) {
      page += 0.5;
    }
    final target = (page.roundToDouble() * step).clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target == position.pixels) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: toleranceFor(position));
  }

  @override
  bool get allowImplicitScrolling => false;
}
