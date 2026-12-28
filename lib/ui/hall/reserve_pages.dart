import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../net/http_client.dart';
import '../../plugins/points.dart';
import '../../state/campus_actions.dart';
import '../../state/reserve.dart';
import '../../systems/hall/hall.dart';
import '../../systems/reserve/reserve.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../browser/browser.dart';
import 'hall_apply_page.dart';

/// 办事大厅里的一个预约大厅（如「中关村校区学生社区成长空间预约」）：按楼宇分组列出
/// 可预约的空间。
class ReserveHallPage extends ConsumerWidget {
  const ReserveHallPage({super.key, required this.hallId, required this.title});

  final int hallId;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final value = ref.watch(reserveResourcesProvider(hallId));
    return Scaffold(
      body: RucAsyncPage(
        title: title,
        longTitle: true,
        value: value,
        onRetry: () => ref.invalidate(reserveResourcesProvider(hallId)),
        data: (resources) {
          // 按楼宇分组，组的先后照服务端的顺序（它按热度排）。
          final groups = <String, List<ReserveResource>>{};
          for (final r in resources) {
            (groups[r.building.isEmpty ? r.campus : r.building] ??= []).add(r);
          }
          return RucPage(
            title: title,
            longTitle: true,
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            // 与空间预约页同一个位置、同一个图标。
            actions: [
              RucBarAction(
                icon: Icons.event_note_rounded,
                tooltip: l10n.reserveMine,
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const ReserveOrdersPage())),
              ),
            ],
            children: [
              if (resources.isEmpty) RucMessage(text: l10n.reserveEmpty),
              for (final MapEntry(key: building, value: rows) in groups.entries) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.m, pageInset, Gap.s),
                  child: Text(building, style: t.label),
                ),
                for (final (i, r) in rows.indexed)
                  RucGroupedItem(
                    first: i == 0,
                    last: i == rows.length - 1,
                    child: _ResourceRow(
                      resource: r,
                      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => AppPages.reserveRoom.of(ReserveResourcePage(resourceId: r.id, title: r.name), data: r.id),
                      )),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _ResourceRow extends StatelessWidget {
  const _ResourceRow({required this.resource, required this.onTap});

  final ReserveResource resource;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(child: Text(resource.name, style: t.rowTitle.copyWith(color: c.textPrimary))),
            const SizedBox(width: Gap.s),
            Text(l10n.reserveCapacity(resource.capacity), style: t.rowMeta.copyWith(color: c.textSecondary)),
            const SizedBox(width: Gap.xs),
            Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// 约一处空间：读须知、挑日期与时段、预约。约好后要填申请表的，直接进那张申请表
/// （带着预约号），与网页一样。
class ReserveResourcePage extends ConsumerStatefulWidget {
  const ReserveResourcePage({super.key, required this.resourceId, required this.title});

  final int resourceId;

  /// 详情到之前先显示的名字。
  final String title;

  @override
  ConsumerState<ReserveResourcePage> createState() => _ReserveResourcePageState();
}

class _ReserveResourcePageState extends ConsumerState<ReserveResourcePage> {
  DateTime? _date;

  /// 选中的格子，按「日期/时段模板」区分（同一模板每天都有）。
  final _picked = <(DateTime, int), ReserveSlot>{};

  bool _noticeRead = false;
  bool _submitting = false;

  /// 没选时段就按了「预约」：按钮上方说明，选上就消失。
  bool _asked = false;

  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// 须知（网页进页就弹）：读完才能约，不读就退出这一页。
  Future<void> _readNotice(ReserveResourceDetail detail) async {
    if (_noticeRead || detail.notice.isEmpty) return;
    _noticeRead = true;
    final l10n = L10n.of(context);
    final ok = await showRucSheet<bool>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (sheet) => RucSheetFrame(
        title: l10n.reserveNoticeTitle,
        action: RucButton(
          label: l10n.reserveNoticeConfirm,
          primary: true,
          onPressed: () => Navigator.of(sheet).pop(true),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.s),
            child: Text(detail.notice, style: sheet.type.body.copyWith(color: sheet.colors.textPrimary)),
          ),
        ],
      ),
    );
    if (ok != true && mounted) Navigator.of(context).pop();
  }

  Future<void> _book(ReserveResourceDetail detail) async {
    final l10n = L10n.of(context);
    final slots = _picked.values.toList()
      ..sort((a, b) => a.date == b.date ? a.from.compareTo(b.from) : a.date.compareTo(b.date));
    final confirmed = await showRucConfirm(
      context,
      title: l10n.reserveConfirmTitle,
      body: [detail.name, for (final s in slots) '${_dateText(l10n, s.date)}  ${s.label}'].join('\n'),
      confirm: l10n.reserveBook,
      dismiss: l10n.hallCancel,
    );
    if (confirmed && mounted) await _send(detail, slots);
  }

  Future<void> _send(ReserveResourceDetail detail, List<ReserveSlot> slots) async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final result = await guardSignedIn(
        context, ref, () => ref.read(campusActionsProvider).bookCommunity(detail.id, slots, name: detail.name));
    if (!mounted) return;
    setState(() => _submitting = false);
    switch (result) {
      case AsyncData(value: ReserveNeedsApplication(:final appointmentId)):
        setState(_picked.clear);
        final matterId = detail.relatedMatterId;
        if (matterId == null) throw StateError('要填申请表，但资源 ${detail.id} 没有关联事项');
        // 关联的申请表不一定在服务目录里（研讨室那几张就不在），按标识直接办。
        final matter = HallFormMatter(
          id: matterId,
          name: detail.relatedMatterName ?? detail.name,
          departments: const [],
          views: 0,
          guide: '',
          pcOnly: false,
        );
        await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
          builder: (_) => AppPages.hallApply.of(HallApplyPage(matter: matter, reserveId: appointmentId), data: matter.id),
        ));
      case AsyncData(value: ReserveDone()):
        setState(_picked.clear);
        await _tell(l10n.reserveDone, null);
        if (mounted) {
          await Navigator.of(context)
              .pushReplacement(MaterialPageRoute<void>(builder: (_) => const ReserveOrdersPage()));
        }
      case AsyncData(value: ReservePendingApplication()):
        await _tell(null, l10n.reservePending);
        if (mounted) {
          await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ReserveOrdersPage()));
        }
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(error: final ReserveRejected rejected):
        // 时间冲突（e 为 2）等，服务端的话原样示人。
        await _tell(rejected.code == '2' ? l10n.reserveConflict : null, errorReason(l10n, rejected));
      case AsyncError(:final error) when outcomeUnknown(error):
        // 时段也重取：约上了的话，那几格已经被自己占掉。
        ref.invalidate(reserveSlotsProvider);
        await showOutcomeUnknown(
          context,
          place: l10n.reserveMine,
          onCheck: () =>
              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ReserveOrdersPage())),
        );
      case AsyncError(:final error):
        await _tell(l10n.reserveFailedTitle, errorReason(l10n, error));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _tell(String? title, String? message) =>
      showRucNotice(context, title: title, body: message, close: L10n.of(context).actionGotIt);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final detail = ref.watch(reserveResourceProvider(widget.resourceId));
    // 下单到一半离开，就不知道约没约上。
    return PopScope(
      canPop: !_submitting,
      child: Scaffold(
        body: RucAsyncPage(
          title: widget.title,
          longTitle: true,
          value: detail,
          onRetry: () => ref.invalidate(reserveResourceProvider(widget.resourceId)),
          data: (d) {
            final web = Uri.parse('https://service.ruc.edu.cn/v2/reserve/m_reserveDetail?id=${d.id}');
            if (d.webOnlyReasons.isNotEmpty) {
              debugPrint('预约 ${d.id} 转网页：${d.webOnlyReasons}');
              return RucPage(
                title: d.name,
                longTitle: true,
                children: [
                  RucMessage(
                    text: l10n.reserveWebOnly,
                    actionLabel: l10n.hallApplyWeb,
                    onAction: () => openInApp(context, web, d.name, refresh: [reserveOrdersProvider]),
                  ),
                ],
              );
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _readNotice(d);
            });
            final today = _today();
            final first = today.add(Duration(days: d.daysAhead.$1));
            final last = today.add(Duration(days: d.daysAhead.$2));
            final days = [for (var day = first; !day.isAfter(last); day = day.add(const Duration(days: 1))) day];
            final date = days.contains(_date) ? _date! : first;
            final slots = ref.watch(reserveSlotsProvider((resource: d.id, from: first, to: last)));
            final place = [d.building, d.address].where((s) => s.isNotEmpty).join(' · ');
            return RucPage(
              title: d.name,
              longTitle: true,
              padding: const EdgeInsets.only(bottom: Gap.xl),
              bottomBar: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_asked && _picked.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: Gap.s),
                        child: Text(l10n.reservePickFirst,
                            style: t.rowMeta.copyWith(color: c.brand), textAlign: TextAlign.center),
                      ),
                    // 没选时段也能按：按了才说差什么。所以不交 null 给按钮，自己淡下去。
                    AnimatedOpacity(
                      opacity: _picked.isEmpty ? 0.4 : 1,
                      duration: Motion.press,
                      curve: Motion.pressCurve,
                      child: RucButton(
                        label: _picked.isEmpty ? l10n.reserveBook : l10n.reserveBookCount(_picked.length),
                        primary: true,
                        busy: _submitting,
                        onPressed: () => _picked.isEmpty ? setState(() => _asked = true) : _book(d),
                      ),
                    ),
                  ],
                ),
              ),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
                  child: Text(
                    [if (place.isNotEmpty) place, l10n.reserveCapacity(d.capacity)].join(' · '),
                    style: t.rowMeta.copyWith(color: c.textSecondary),
                  ),
                ),
                SizedBox(
                  height: 76,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: pageInset),
                    children: [
                      for (final day in days)
                        _DayChip(
                          weekday: _weekday(l10n, day),
                          day: '${day.month}/${day.day}',
                          selected: day == date,
                          marked: _picked.keys.any((k) => k.$1 == day),
                          onTap: () => setState(() => _date = day),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: Gap.m),
                RucAsync(
                  value: slots,
                  onRetry: () => ref.invalidate(reserveSlotsProvider),
                  data: (byDate) {
                    final list = [for (final s in byDate[date] ?? const <ReserveSlot>[]) if (s.status != 4) s];
                    if (list.isEmpty) return RucMessage(text: l10n.reserveSlotsEmpty);
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: pageInset),
                      child: GridView(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisExtent: 64,
                          mainAxisSpacing: Gap.s,
                          crossAxisSpacing: Gap.s,
                        ),
                        children: [
                          for (final s in list)
                            _SlotCell(
                              slot: s,
                              selected: _picked.containsKey((s.date, s.timeId)),
                              onTap: s.bookable
                                  ? () {
                                      HapticFeedback.selectionClick();
                                      setState(() {
                                        final key = (s.date, s.timeId);
                                        if (_picked.remove(key) == null) _picked[key] = s;
                                      });
                                    }
                                  : null,
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  String _dateText(L10n l10n, DateTime day) => '${day.month}/${day.day} ${_weekday(l10n, day)}';
}

String _weekday(L10n l10n, DateTime day) => [
      l10n.weekdayMon,
      l10n.weekdayTue,
      l10n.weekdayWed,
      l10n.weekdayThu,
      l10n.weekdayFri,
      l10n.weekdaySat,
      l10n.weekdaySun,
    ][day.weekday - 1];

class _DayChip extends StatelessWidget {
  const _DayChip({
    required this.weekday,
    required this.day,
    required this.selected,
    required this.marked,
    required this.onTap,
  });

  final String weekday;
  final String day;
  final bool selected;

  /// 这一天有选中的时段。
  final bool marked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final fg = selected ? c.surface : c.textPrimary;
    return Padding(
      padding: const EdgeInsets.only(right: Gap.s),
      child: Material(
        color: selected ? c.textPrimary : c.surface,
        shape: rucShape(Radii.control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 56,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(weekday, style: t.rowMeta.copyWith(color: selected ? c.surface : c.textSecondary)),
                Text(day, style: (selected ? t.button : t.rowTitle).copyWith(color: fg)),
                const SizedBox(height: 2),
                Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(color: marked ? c.brand : Colors.transparent, shape: BoxShape.circle),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 一格时段：可预约的能点，选中的实心深色；其余写明为什么约不了。
class _SlotCell extends StatelessWidget {
  const _SlotCell({required this.slot, required this.selected, required this.onTap});

  final ReserveSlot slot;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    // 状态取自网页模板：0 已过期，1 可约（余量为 0 时约满），3 约满，5 未开放。2 是
    // 要付费的格子，本应用不收费，不让选。
    final note = switch (slot) {
      ReserveSlot(bookable: true) => null,
      ReserveSlot(status: 0) => l10n.reserveSlotPast,
      ReserveSlot(status: 1) || ReserveSlot(status: 3) => l10n.reserveSlotFull,
      ReserveSlot(status: 5) => l10n.reserveSlotClosed,
      _ => l10n.reserveSlotUnavailable,
    };
    final enabled = onTap != null;
    return Material(
      color: selected ? c.textPrimary : (enabled ? c.surface : c.surfaceMuted),
      shape: rucShape(Radii.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _clock(slot.from, slot.to),
                style: (selected ? t.button : t.rowTitle)
                    .copyWith(color: selected ? c.surface : (enabled ? c.textPrimary : c.textTertiary)),
              ),
              if (note != null) Text(note, style: t.rowMeta.copyWith(color: c.textTertiary)),
            ],
          ),
        ),
      ),
    );
  }

  static String _clock(Duration from, Duration to) {
    String hm(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}';
    return '${hm(from)}–${hm(to)}';
  }
}

/// 自己在预约大厅里的预约：资源、时段、状态，能取消的可取消。
class ReserveOrdersPage extends ConsumerStatefulWidget {
  const ReserveOrdersPage({super.key});

  @override
  ConsumerState<ReserveOrdersPage> createState() => _ReserveOrdersPageState();
}

class _ReserveOrdersPageState extends ConsumerState<ReserveOrdersPage> {
  /// 正在取消的那一条，在它那一行转圈。
  int? _cancelling;

  Future<void> _confirmCancel(ReserveOrder order) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.reserveCancelTitle,
      body: l10n.reserveCancelWhich(order.resourceName, order.periodText),
      confirm: l10n.reserveCancel,
      dismiss: l10n.reserveCancelKeep,
      destructive: true,
    );
    if (ok && mounted) await _cancel(order);
  }

  Future<void> _cancel(ReserveOrder order) async {
    final l10n = L10n.of(context);
    setState(() => _cancelling = order.id);
    final result = await guardSignedIn(context, ref, () => ref.read(campusActionsProvider).cancelCommunity(order));
    if (!mounted) return;
    setState(() => _cancelling = null);
    switch (result) {
      case AsyncData():
        ScaffoldMessenger.of(context).showRucSnackBar(l10n.reserveCancelled);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.reserveCancelFailedTitle, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    return Scaffold(
      body: RucAsyncPage(
        title: l10n.reserveMine,
        longTitle: true,
        value: ref.watch(reserveOrdersProvider),
        onRetry: () => ref.invalidate(reserveOrdersProvider),
        data: (orders) => RucPage(
          title: l10n.reserveMine,
          longTitle: true,
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            if (orders.isEmpty) RucMessage(text: l10n.reserveOrdersEmpty),
            for (final (i, o) in orders.indexed)
              RucGroupedItem(
                first: i == 0,
                last: i == orders.length - 1,
                child: PluginWrap.item(
                  point: communityItem,
                  rowInset: Gap.l,
                  data: o,
                  builder: (context, item) => Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, Gap.m),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              item.withAfterTitle(
                                Text(
                                  item.text('name', o.resourceName),
                                  style: item.title(t.rowTitle.copyWith(color: c.textPrimary)),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [item.text('text', o.periodText), item.text('status', o.statusText)].where((s) => s.isNotEmpty).join(' · '),
                                style: t.rowMeta.copyWith(color: c.textSecondary),
                              ),
                              item.belowInfo(),
                            ],
                          ),
                        ),
                        if (o.cancellable)
                          _cancelling == o.id
                              ? const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: Gap.m),
                                  child: RucSpinner(size: 16),
                                )
                              : RucTextButton(label: l10n.reserveCancel, onPressed: () => _confirmCancel(o)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
