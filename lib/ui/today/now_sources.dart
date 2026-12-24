/// 「此刻」里说哪些事：App 自带的一类一个插件（[NowSource]），迷你应用用 provide 加自己的、用 after 改别人给的
/// （[todayNow]，编码在 plugins/now_services.dart）。画成什么样在 today_now.dart。
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../systems/library/library.dart';
import '../../state/library.dart';
import '../../l10n/l10n.dart';
import '../../state/academic.dart';
import '../../state/booking.dart';
import '../../state/evaluation.dart';
import '../../state/grade_watch.dart';
import '../../state/hall.dart';
import '../../state/hospital.dart';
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
import '../../systems/hospital/hospital.dart';
import '../../systems/portal/identity.dart';
import '../../systems/undergraduate/exams.dart';
import '../../systems/visitor/visitor.dart';
import '../booking/room_timeline.dart';
import '../card/card_format.dart';
import '../hospital/hospital_page.dart';
import '../repair/repair_common.dart';
import '../repair/repair_detail_page.dart';
import '../../systems/repair/repair.dart';
import '../visitor/visitor_page.dart' show visitorStatusText;
import 'tiles/tile_levels.dart';
import 'tiles/tile_options.dart';
import 'tiles/tile_specs.dart';
import 'tiles/tile_surface.dart';
import 'upcoming_reservations.dart';
import '../entries.dart';
import '../../plugins/builtin/item_plugin.dart';
import '../../plugins/kernel.dart';
import '../../plugins/points.dart';
import '../../state/plugins.dart';

/// 此刻里的一件事。
class NowItem {
  const NowItem({
    required this.key,
    required this.kind,
    required this.icon,
    required this.label,
    required this.title,
    required this.open,
    required this.refresh,
    this.when,
    this.status,
    this.after,
    this.urgent = false,
    this.at,
    this.from,
    this.until,
    this.app,
  });

  /// 认人用：同一件事前后两次画出来是同一张卡。
  final String key;

  /// 哪一类，设置里按类开关；迷你应用给的没有。
  final NowKind? kind;
  final IconData icon;

  /// 第一行开头：是什么，如「上课」「访客」。
  final String label;

  /// 什么时候、怎么样了，如「8 分钟后」。
  final String? when;

  /// 学校系统给的状态（「处理中」「正常」），在第一行里用强调色标出来。
  final String? status;

  /// 最后再跟的一段（「明天 14:00」「步行约 6 分钟」）。
  final String? after;

  /// 第二行，卡的主角：如「网络与通信 · 立德807」。
  final String title;

  /// 紧急：整张反色，排在最前。
  final bool urgent;

  /// 按它排先后；没有具体时刻的（有了结果、余额低）排在有时刻的后面。
  final DateTime? at;

  /// 什么时候开始出现、到什么时候不再出现，不写就一直在。应用的函数不会每分钟跑，由 App 照这两样收放。
  final DateTime? from;
  final DateTime? until;

  /// 哪个迷你应用给的（`app:编号`）。
  final String? app;

  NowItem changed({String? label, String? title, bool? urgent, String? when}) => NowItem(
    key: key,
    kind: kind,
    icon: icon,
    label: label ?? this.label,
    title: title ?? this.title,
    open: open,
    refresh: refresh,
    when: when ?? this.when,
    status: status,
    after: after,
    urgent: urgent ?? this.urgent,
    at: at,
    from: from,
    until: until,
    app: app,
  );

  final Future<void> Function(BuildContext context, TodayNav nav) open;

  /// 下拉刷新时重取什么：这件事背后的源。
  final TileRefresh refresh;
}

/// 课、考试在手上的数据多久以内还算数。
const _scheduleWithin = Duration(hours: 12);

/// 余额、电量在手上的数据多久以内还算数：变化慢，比新鲜期放宽。
const _slowWithin = Duration(hours: 3);

/// 一类事找自己要说的几件时用到的东西。
class NowScope {
  NowScope(this.ref, this.l10n, this.now)
    : placed = {for (final s in ref.watch(todayTilesProvider)) ...s.members},
      today = DateTime(now.year, now.month, now.day) {
    // 手上的东西变了（取到了、失败了）、「看过的」前移了，就重新判断。
    ref.watch(sourceLedgerProvider);
    ref.watch(seenRevisionProvider);
  }

  final WidgetRef ref;
  final L10n l10n;
  final DateTime now;

  /// 今天页上放着的磁贴：放了的由磁贴自己说。
  final Set<String> placed;
  final DateTime today;
  late final tomorrow = today.add(const Duration(days: 1));

  /// 手上还算数的那份，不为此刻去取。
  T? peek<T>(FutureProvider<T> provider, {Duration? within}) =>
      ref.read(sourceLedgerProvider.notifier).inHand(provider, within: within) ? ref.read(provider).value : null;

  String clock(DateTime at) => DateFormat.Hm().format(at);

  String until(DateTime start) {
    final minutes = start.difference(now).inMinutes;
    if (!start.isAfter(now)) return l10n.nowOngoing;
    return minutes < 1 ? l10n.nowStarting : l10n.nowInMinutes(minutes);
  }

  /// 应用只给时刻，写成什么样由 App 定：一小时内说还有几分钟，今天、明天写钟点，再远写日期。
  String near(DateTime at) {
    if (at.difference(now) <= const Duration(hours: 1)) return until(at);
    final day = DateTime(at.year, at.month, at.day);
    if (day == today) return l10n.nowToday(clock(at));
    if (day == tomorrow) return l10n.nowTomorrow(clock(at));
    return DateFormat('M/d HH:mm').format(at);
  }
}

/// 自带的一类。
class NowSource {
  const NowSource(this.kind, this.find);

  final NowKind kind;
  final List<NowItem> Function(NowScope s) find;
}

String _sourceId(NowSource source) => source.kind.name;
String _itemKey(NowItem item) => item.key;

/// App 自带的各类。应用能整类代替（`replace('today.now.exams')`），再用 `provide('today.now@1')` 说自己的。
const nowSources = ListMethod<void, NowSource>(
  'today.now.sources@1',
  id: _sourceId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

const nowSourcePrefix = 'today.now.';

typedef NowRequest = ({DateTime day, List<NowItem> items});

/// 此刻要说的全部，参数是自带各类找出来的。
const todayNow = ListMethod<NowRequest, NowItem>(
  'today.now@1',
  id: _itemKey,
  policy: ServicePolicy(provide: Trust.user),
);

List<Plugin> nowPlugins() => [
  ...itemPlugins(nowSourcePrefix, nowSources, builtinNowSources, open: (_) => true),
  _NowPlugin(),
];

class _NowPlugin extends Plugin {
  @override
  String get id => 'app.today.now';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.contribute(todayNow, (request) => request.items);
}

/// 此刻要说的事，紧急的在前，其余按时间。
List<NowItem> nowItems(WidgetRef ref, L10n l10n, DateTime now) {
  final settings = ref.watch(todaySettingsProvider);
  if (!settings.nowOn) return [];
  ref
    ..watch(serviceRevisionProvider(nowSources))
    ..watch(serviceRevisionProvider(todayNow));
  final kernel = ref.watch(pluginKernelProvider);
  final scope = NowScope(ref, l10n, now);
  final found = [
    for (final source in kernel.get(nowSources, null))
      if (settings.shows(source.kind)) ...source.find(scope),
  ];
  final items = [
    for (final item in kernel.get(todayNow, (day: scope.today, items: found)))
      if (!(item.from?.isAfter(now) ?? false) && (item.until?.isAfter(now) ?? true))
        switch (item) {
          NowItem(app: _?, kind: null, :final at?) => item.changed(when: scope.near(at)),
          _ => item,
        },
  ];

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

/// 打开服务页上的那一项：应用代替了它，开的就是那个应用。
Future<void> Function(BuildContext context, TodayNav nav) _feature(String id) =>
    (context, _) => ProviderScope.containerOf(context, listen: false).read(appEntriesProvider).feature(id)!.open(context);

final builtinNowSources = [
  const NowSource(NowKind.classes, _classes),
  const NowSource(NowKind.reservations, _reservations),
  const NowSource(NowKind.evaluation, _evaluation),
  const NowSource(NowKind.exams, _exams),
  const NowSource(NowKind.applications, _applications),
  const NowSource(NowKind.money, _money),
  const NowSource(NowKind.visitors, _visitors),
  const NowSource(NowKind.repairs, _repairs),
  const NowSource(NowKind.library, _library),
  const NowSource(NowKind.hospital, _hospital),
];

/// 下一节课。课表磁贴自己会说。
List<NowItem> _classes(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (!s.placed.contains('schedule')) {
    final outlook = s.peek(scheduleOutlookProvider, within: _scheduleWithin);
    // 「今天剩下的」是取的时候算的，这里按此刻从当天的全部课里重新找。
    final todayDay = outlook?.days.where((d) => d.day == s.today).firstOrNull;
    final next = (todayDay?.events.where((e) => !e.allDay && e.from.isAfter(s.now)).toList()
          ?..sort((a, b) => a.from.compareTo(b.from)))
        ?.firstOrNull;
    if (next != null && next.from.difference(s.now) <= const Duration(hours: 1)) {
      final name = ref.read(scheduleCoursesProvider).value?[next.title]?.course ?? next.title;
      final walk = walkToRoom(ref.watch(hereOnOpenProvider).value, ref.watch(campusPlacesProvider).value, next.location);
      items.add(NowItem(
        key: 'class:${next.from}',
        kind: NowKind.classes,
        icon: Icons.schedule_rounded,
        label: l10n.nowClass,
        when: s.until(next.from),
        after: walk == null ? null : l10n.nowWalk(walk),
        title: [name, if (next.location.isNotEmpty) next.location].join(' · '),
        urgent: next.from.difference(s.now) <= const Duration(minutes: 10),
        at: next.from,
        open: (_, nav) async => nav.openTimetable(),
        refresh: TileRefresh([scheduleOutlookProvider]),
      ));
    }
  }
  return items;
}

/// 今天的预约。
List<NowItem> _reservations(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (!s.placed.contains('reservations')) {
    final records = s.peek(myReservationsProvider);
    for (final (r, isTomorrow) in upcomingReservations(records ?? const [], now: s.now)) {
      if (isTomorrow) continue;
      final start = r.date.add(r.from);
      final soon = start.difference(s.now) <= const Duration(minutes: 30);
      items.add(NowItem(
        key: 'reservation:${r.site.system.id.name}:${r.id}',
        kind: NowKind.reservations,
        icon: Icons.meeting_room_rounded,
        label: l10n.nowReservation,
        when: start.difference(s.now) <= const Duration(hours: 1) ? s.until(start) : clockText(r.from),
        title: r.roomName,
        urgent: soon,
        at: start,
        open: _feature('reservations'),
        refresh: builtinTile('reservations').refresh!(),
      ));
    }
  }
  return items;
}

/// 评教：放没放磁贴都说。
List<NowItem> _evaluation(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
    if (ref.watch(evaluationReminderProvider).value case final reminder?) {
      final days = reminder.daysLeft(s.now);
      items.add(NowItem(
        key: 'evaluation:${reminder.batch.id}',
        kind: NowKind.evaluation,
        icon: Icons.rate_review_rounded,
        label: l10n.nowEvaluation,
        when: evaluationDaysText(l10n, days),
        title: l10n.nowPending(reminder.pending.length),
        urgent: reminder.urgent(s.now),
        at: s.today.add(Duration(days: days + 1)),
        open: _feature('evaluation'),
        refresh: builtinTile('evaluation').refresh!(),
      ));
    }
  return items;
}

/// 今天、明天的考试。考试周前后才去取，其余时候只看手上的。
List<NowItem> _exams(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (!s.placed.contains('exams')) {
    final batches = examsDue(ref, s.now)
        ? ref.watch(examsProvider).value
        : s.peek(examsProvider, within: Sources.exams.maxAge);
    for (final (batch, exams) in batches ?? const <(ExamBatch, List<Exam>)>[]) {
      for (final exam in exams) {
        final slot = exam.slot;
        if (slot == null || (slot.day != s.today && slot.day != s.tomorrow)) continue;
        final start = slot.day.add(slot.from);
        if (!slot.day.add(slot.to).isAfter(s.now)) continue;
        items.add(NowItem(
          key: 'exam:${batch.id}:${exam.className ?? exam.course}',
          kind: NowKind.exams,
          icon: Icons.edit_note_rounded,
          label: l10n.nowExam,
        when: !start.isAfter(s.now)
              ? l10n.nowExamStarted
              : start.difference(s.now) <= const Duration(hours: 1)
                  ? s.until(start)
                  : slot.day == s.today
                      ? l10n.nowToday(s.clock(start))
                      : l10n.nowTomorrow(s.clock(start)),
          title: [exam.course, ?exam.room].join(' · '),
          urgent: start.difference(s.now) <= const Duration(hours: 1),
          at: start,
          open: _feature('exams'),
          refresh: builtinTile('exams').refresh!(),
        ));
      }
    }
  }
  return items;
}

/// 办事大厅的申请有了结果。
List<NowItem> _applications(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (!s.placed.contains('applications')) {
    final applications = s.peek(hallApplicationsProvider, within: Sources.hallApplications.maxAge);
    if (applications != null) {
      for (final a in worthTelling(ref.read(hallSourceProvider).peek(applications, hallSeenCursor))) {
        items.add(NowItem(
          key: 'application:${a.instId}',
          kind: NowKind.applications,
          icon: Icons.assignment_turned_in_rounded,
          label: l10n.nowApplication,
        when: a.statusText,
          title: a.name,
          open: _feature('applications'),
          refresh: TileRefresh([hallApplicationsProvider]),
        ));
      }
    }
  }
  return items;
}

/// 余额、电量低到紧急。用磁贴的默认阈值判断。
List<NowItem> _money(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (!s.placed.contains('balance')) {
    final account = s.peek(cardAccountProvider, within: _slowWithin);
    if (account != null && balanceLevel(ref.read, TileConfig.none) == TileLevel.urgent) {
      items.add(NowItem(
        key: 'balance',
        kind: NowKind.money,
        icon: Icons.account_balance_wallet_rounded,
        label: l10n.nowBalance,
        when: l10n.nowLow,
        title: yuanSign(account.balance),
        urgent: true,
        open: (_, nav) async => nav.openCard(),
        refresh: TileRefresh([cardAccountProvider]),
      ));
    }
  }
  if (!s.placed.contains('power')) {
    final kwh = s.peek(dormPowerProvider, within: _slowWithin)?.power?.kwh;
    if (kwh != null && powerLevel(ref.read, TileConfig.none) == TileLevel.urgent) {
      items.add(NowItem(
        key: 'power',
        kind: NowKind.money,
        icon: Icons.bolt_rounded,
        label: l10n.nowPower,
        when: l10n.nowLow,
        title: l10n.tileOptKwh(NumberFormat('0.#').format(kwh)),
        urgent: true,
        open: _feature('power'),
        refresh: TileRefresh([dormPowerProvider]),
      ));
    }
  }
  return items;
}

/// 今天、明天的访客：只对用过访客预约的人去取。
List<NowItem> _visitors(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (ref.watch(visitorUsedProvider)) {
    final bookings = ref.watch(visitorBookingsProvider).value ?? const <VisitorBooking>[];
    for (final b in bookings) {
      final day = DateTime(b.start.year, b.start.month, b.start.day);
      if (!b.status.upcoming || (day != s.today && day != s.tomorrow) || !b.end.isAfter(s.now)) continue;
      items.add(NowItem(
        key: 'visitor:${b.orderId}',
        kind: NowKind.visitors,
        icon: Icons.badge_rounded,
        label: l10n.nowVisitor,
        status: visitorStatusText(l10n, b.status),
        after: day == s.tomorrow
            ? l10n.nowTomorrow(s.clock(b.start))
            : b.start.difference(s.now) <= const Duration(hours: 1)
                ? s.until(b.start)
                : s.clock(b.start),
        title: b.name,
        urgent: b.start.difference(s.now) <= const Duration(minutes: 30),
        at: b.start,
        open: _feature('visitor'),
        refresh: TileRefresh([visitorBookingsProvider]),
      ));
    }
  }
  return items;
}

/// 校医院今天、明天的号，只对挂过号的人去取。过了就诊时间和取号的截止时间就不再说。
List<NowItem> _hospital(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  if (!ref.watch(hospitalUsedProvider)) return const [];
  return [
    for (final b in ref.watch(hospitalBookingsProvider).value ?? const <HospitalBooking>[])
      if (b.active &&
          (b.day == s.today || b.day == s.tomorrow) &&
          (b.start.isAfter(s.now) || b.pickUpBy.isAfter(s.now)))
        NowItem(
          key: 'hospital:${b.start.toIso8601String()}',
          kind: NowKind.hospital,
          icon: Icons.local_hospital_rounded,
          label: l10n.nowHospital,
          after: b.day == s.tomorrow
              ? l10n.nowTomorrow(l10n.hospitalPickUpBy(s.clock(b.pickUpBy)))
              : b.pickUpBy.isAfter(s.now)
                  ? l10n.hospitalPickUpBy(s.clock(b.pickUpBy))
                  : null,
          title: '${b.department} · ${s.clock(b.start)}',
          urgent: b.day == s.today && b.start.difference(s.now) <= const Duration(minutes: 30),
          at: b.start,
          open: (context, _) => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => AppPages.hospital(HospitalPage(booking: b))),
          ),
          refresh: TileRefresh([hospitalBookingsProvider]),
        ),
  ];
}

/// 报修：还在处理的，和上次在报修页看过以来有了结果的。只对在 App 里提交过报修的人
/// 去取。学校系统不给预计完成时间，第一行只写状态。
List<NowItem> _repairs(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  final items = <NowItem>[];
  if (ref.watch(repairSubmittedProvider)) {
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
          label: l10n.nowRepair,
          status: repairStateLabel(l10n, t.state),
          title: repairKindName(l10n, t.kind),
          open: (context, _) => Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => RepairDetailPage(ticket: t))),
          refresh: TileRefresh([repairTicketsProvider]),
        ));
      }
    }
  }
  return items;
}

/// 今天、明天到期和已经逾期的书：只对用过图书馆的人去取。同一天的几本合成一张。
List<NowItem> _library(NowScope s) {
  final NowScope(:ref, :l10n) = s;
  if (!ref.watch(libraryUsedProvider)) return const [];
  final byDay = <DateTime, List<LibraryLoan>>{};
  for (final loan in ref.watch(libraryLoansProvider).value?.loans ?? const <LibraryLoan>[]) {
    if (loan.due case final due? when !due.isAfter(s.tomorrow)) (byDay[due] ??= []).add(loan);
  }
  return [
    for (final MapEntry(key: due, value: books) in byDay.entries)
      NowItem(
        key: 'library:${due.toIso8601String()}',
        kind: NowKind.library,
        icon: Icons.local_library_rounded,
        label: l10n.nowReturnBook,
        when: due == s.tomorrow
            ? l10n.agendaTomorrow
            : due == s.today
                ? l10n.agendaToday
                : l10n.libraryOverdue,
        title: books.length == 1 ? books.single.title : l10n.nowReturnBooks(books.first.title, books.length),
        open: _feature('library'),
        refresh: TileRefresh([libraryLoansProvider]),
      ),
  ];
}
