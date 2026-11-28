import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/reserve.dart';
import '../../systems/hall/hall.dart';
import '../../systems/reserve/reserve.dart';
import '../async_view.dart';
import '../web_page.dart';
import 'hall_apply_page.dart';
import 'hall_matter_page.dart';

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
      body: SafeArea(
        child: RucAsync(
          value: value,
          onRetry: () => ref.invalidate(reserveResourcesProvider(hallId)),
          data: (resources) {
            // 按楼宇分组，组的先后照服务端的顺序（它按热度排）。
            final groups = <String, List<ReserveResource>>{};
            for (final r in resources) {
              (groups[r.building.isEmpty ? r.campus : r.building] ??= []).add(r);
            }
            return ListView(
              padding: const EdgeInsets.only(bottom: Gap.xxl),
              children: [
                HallTitle(text: title),
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
                  child: RucButton(
                    label: l10n.reserveMine,
                    icon: Icons.event_note_rounded,
                    onPressed: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => const ReserveOrdersPage())),
                  ),
                ),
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
                          builder: (_) => ReserveResourcePage(resourceId: r.id, title: r.name),
                        )),
                      ),
                    ),
                ],
              ],
            );
          },
        ),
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

  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// 须知（网页进页就弹）：读完才能约，不读就退出这一页。
  Future<void> _readNotice(ReserveResourceDetail detail) async {
    if (_noticeRead || detail.notice.isEmpty) return;
    _noticeRead = true;
    final l10n = L10n.of(context);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: context.colors.surface,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.s),
                child: Text(l10n.reserveNoticeTitle, style: sheet.type.heading),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                  child: Text(detail.notice, style: sheet.type.body.copyWith(color: sheet.colors.textPrimary)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(Gap.l),
                child: RucButton(
                  label: l10n.reserveNoticeConfirm,
                  primary: true,
                  onPressed: () => Navigator.of(sheet).pop(true),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok != true && mounted) Navigator.of(context).pop();
  }

  Future<void> _book(ReserveResourceDetail detail) async {
    final l10n = L10n.of(context);
    final slots = _picked.values.toList()
      ..sort((a, b) => a.date == b.date ? a.from.compareTo(b.from) : a.date.compareTo(b.date));
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.reserveConfirmTitle, style: context.type.heading),
        content: Text(
          [detail.name, for (final s in slots) '${_dateText(l10n, s.date)}  ${s.label}'].join('\n'),
          style: context.type.body,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.hallCancel)),
          TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(l10n.reserveBook)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _submitting = true);
    final result = await AsyncValue.guard(() => ref.read(reserveRepositoryProvider).book(detail.id, slots));
    if (!mounted) return;
    setState(() => _submitting = false);
    ref
      ..invalidate(reserveSlotsProvider)
      ..invalidate(reserveOrdersProvider);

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
          logo: null,
          guide: '',
          pcOnly: false,
        );
        await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
          builder: (_) => HallApplyPage(matter: matter, reserveId: appointmentId),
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
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(error: final ReserveRejected rejected):
        // 时间冲突（e 为 2）等，服务端的话原样示人。
        await _tell(rejected.code == '2' ? l10n.reserveConflict : null, '$rejected');
      case AsyncError(:final error):
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _tell(String? title, String? message) => showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          backgroundColor: context.colors.surface,
          title: title == null ? null : Text(title, style: context.type.heading),
          content: message == null ? null : Text(message, style: context.type.body),
          actions: [TextButton(onPressed: () => Navigator.of(dialog).pop(), child: Text(L10n.of(dialog).hallOk))],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final detail = ref.watch(reserveResourceProvider(widget.resourceId));
    return Scaffold(
      body: SafeArea(
        child: RucAsync(
          value: detail,
          onRetry: () => ref.invalidate(reserveResourceProvider(widget.resourceId)),
          data: (d) {
            final web = Uri.parse('https://service.ruc.edu.cn/v2/reserve/m_reserveDetail?id=${d.id}');
            if (d.webOnlyReasons.isNotEmpty) {
              debugPrint('预约 ${d.id} 转网页：${d.webOnlyReasons}');
              return ListView(
                children: [
                  HallTitle(text: d.name),
                  RucMessage(
                    text: l10n.reserveWebOnly,
                    actionLabel: l10n.hallApplyWeb,
                    onAction: () => openInApp(context, web, d.name),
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
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: Gap.xl),
                    children: [
                      HallTitle(text: d.name),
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
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
                  child: RucButton(
                    label: _picked.isEmpty ? l10n.reserveBook : l10n.reserveBookCount(_picked.length),
                    primary: true,
                    busy: _submitting,
                    onPressed: _picked.isEmpty ? null : () => _book(d),
                  ),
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
class ReserveOrdersPage extends ConsumerWidget {
  const ReserveOrdersPage({super.key});

  Future<void> _cancel(BuildContext context, WidgetRef ref, ReserveOrder order) async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.reserveCancel, style: context.type.heading),
        content: Text(l10n.reserveCancelBody, style: context.type.body),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.hallCancel)),
          TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(l10n.reserveCancel)),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final result = await AsyncValue.guard(() => ref.read(reserveRepositoryProvider).cancel(order));
    if (!context.mounted) return;
    ref
      ..invalidate(reserveOrdersProvider)
      ..invalidate(reserveSlotsProvider);
    switch (result) {
      case AsyncData():
        break;
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    return Scaffold(
      body: SafeArea(
        child: RucAsync(
          value: ref.watch(reserveOrdersProvider),
          onRetry: () => ref.invalidate(reserveOrdersProvider),
          data: (orders) => ListView(
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            children: [
              HallTitle(text: l10n.reserveMine),
              if (orders.isEmpty) RucMessage(text: l10n.reserveOrdersEmpty),
              for (final (i, o) in orders.indexed)
                RucGroupedItem(
                  first: i == 0,
                  last: i == orders.length - 1,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, Gap.m),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(o.resourceName, style: t.rowTitle.copyWith(color: c.textPrimary)),
                              const SizedBox(height: 2),
                              Text(
                                [o.periodText, o.statusText].where((s) => s.isNotEmpty).join(' · '),
                                style: t.rowMeta.copyWith(color: c.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        if (o.cancellable)
                          RucTextButton(label: l10n.reserveCancel, onPressed: () => _cancel(context, ref, o)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
