import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hospital.dart';
import '../../systems/hospital/hospital.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import '../format.dart';
import 'booking_sheet.dart';
import 'department_sheet.dart';
import 'records_view.dart';

/// 校医院：挂号（一屏看各科一周的号）与就诊记录。
class HospitalPage extends ConsumerStatefulWidget {
  const HospitalPage({super.key, this.booking});

  /// 从「今天」页点进来的那条挂号，进来就打开它的详情。
  final HospitalBooking? booking;

  @override
  ConsumerState<HospitalPage> createState() => _HospitalPageState();
}

class _HospitalPageState extends ConsumerState<HospitalPage> {
  final _scroll = ScrollController();
  bool _records = false;

  @override
  void initState() {
    super.initState();
    if (widget.booking case final booking?) {
      // 等转场走完再开面板，两段动画叠着看不清。
      Future<void>.delayed(Motion.page, () {
        if (mounted) unawaited(BookingSheet.open(context, booking));
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_records) {
      ref.invalidate(hospitalRecordsProvider);
      await ref.read(hospitalRecordsProvider.future);
      return;
    }
    ref
      ..invalidate(hospitalBoardProvider)
      ..invalidate(hospitalBookingsProvider);
    // 挂号记录取不到时上面自己会说，这里只等号源。
    await ref.read(hospitalBoardProvider.future);
  }

  Future<void> _open(HospitalDepartment department) async {
    final booked = await DepartmentSheet.open(context, department);
    if (booked != true || !mounted || !_scroll.hasClients) return;
    unawaited(_scroll.animateTo(0, duration: Motion.of(context, Motion.enter), curve: Motion.enterCurve));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    ref.listen(hospitalBookingsProvider, (_, next) {
      if (next.value?.any((b) => b.active) ?? false) unawaited(rememberHospitalUsed(ref));
    });
    void web(String path, String title) => unawaited(openInApp(context, hospitalWeb(path), title));
    return Scaffold(
      body: RucPage(
        title: l10n.hospitalTitle,
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        onRefresh: _refresh,
        actions: [
          RucMenu(
            semanticLabel: l10n.hospitalMore,
            groups: [
              [RucMenuItem(label: l10n.hospitalRules, onTap: () => unawaited(showHospitalRules(context)))],
              [
                RucMenuItem(
                  icon: Icons.north_east_rounded,
                  label: l10n.hospitalReimburse,
                  onTap: () => web('/weixin_baoxiao', l10n.hospitalReimburse),
                ),
                RucMenuItem(
                  icon: Icons.north_east_rounded,
                  label: l10n.hospitalReimburseThird,
                  onTap: () => web('/weixin_menu', l10n.hospitalReimburseThird),
                ),
              ],
            ],
            triggerBuilder: (context, toggle) =>
                RucBarAction(icon: Icons.more_horiz_rounded, tooltip: l10n.hospitalMore, onPressed: toggle),
          ),
        ],
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: _Tabs(
              labels: [l10n.hospitalRegister, l10n.hospitalRecords],
              selected: _records ? 1 : 0,
              onChanged: (i) => setState(() => _records = i == 1),
            ),
          ),
          RucSwitcher(
            child: _records
                ? const HospitalRecordsView(key: ValueKey('records'))
                : Column(
                    key: const ValueKey('register'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _MyBookings(),
                      RucAsync(
                        value: ref.watch(hospitalBoardProvider),
                        onRetry: () => ref.invalidate(hospitalBoardProvider),
                        data: (board) => _Board(board: board, onTap: _open),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// 学校网页的一页。不带身份，打开时学校自己走一遍登录。
Uri hospitalWeb(String path) => Uri.https('xyywx.ruc.edu.cn', path);

/// 账号下还没有就诊人：挂号和记录都要它，只能在学校网页上添加。
class NoPatientMessage extends StatelessWidget {
  const NoPatientMessage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucMessage(
      text: l10n.hospitalNoPatient,
      actionLabel: l10n.hospitalAddPatient,
      onAction: () => unawaited(openInApp(
        context,
        hospitalWeb('/binding.php'),
        l10n.hospitalAddPatient,
        refresh: [hospitalBookingsProvider, hospitalRecordsProvider, hospitalFormProvider],
      )),
    );
  }
}

/// 整行的两段切换，与预约页的日期条是同一种样子。
class _Tabs extends StatelessWidget {
  const _Tabs({required this.labels, required this.selected, required this.onChanged});

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Container(
      padding: const EdgeInsets.all(Gap.xs),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Row(
        children: [
          for (final (i, label) in labels.indexed)
            Expanded(
              child: Semantics(
                selected: i == selected,
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: i == selected ? null : () => onChanged(i),
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.press),
                    height: 44,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: i == selected ? c.textPrimary : c.textPrimary.withValues(alpha: 0),
                      shape: rucShape(Radii.concentric(Radii.card, Gap.xs)),
                    ),
                    child: Text(
                      label,
                      style: i == selected
                          ? t.button.copyWith(color: c.surface)
                          : t.rowTitle.copyWith(color: c.textSecondary),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 还没就诊的号：最近的一条是反色的主角卡，再有的排成普通行。没有就不占地方。
class _MyBookings extends ConsumerStatefulWidget {
  const _MyBookings();

  @override
  ConsumerState<_MyBookings> createState() => _MyBookingsState();
}

class _MyBookingsState extends ConsumerState<_MyBookings> {
  /// 收起的时候还要画着刚取消的那条。
  List<HospitalBooking> _shown = const [];

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(hospitalBookingsProvider);
    if (value.hasError && !value.isLoading && !value.showsValue) {
      return value.error is HospitalNoPatient
          ? const NoPatientMessage()
          // 号源也没取到时只说一遍，由下面的总表说。
          : ref.watch(hospitalBoardProvider).showsValue
              ? RucAsync(
                  value: value,
                  onRetry: () => ref.invalidate(hospitalBookingsProvider),
                  data: (_) => const SizedBox.shrink(),
                )
              : const SizedBox.shrink();
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final coming = [
      for (final b in value.value ?? const <HospitalBooking>[])
        if (b.active && !b.day.isBefore(today)) b,
    ]..sort((a, b) => a.start.compareTo(b.start));
    if (coming.isNotEmpty) _shown = coming;
    return RucExpand(
      open: coming.isNotEmpty,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, Gap.m - 2, pageInset, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _NextBooking(booking: _shown.first, today: today),
            if (_shown.length > 1) ...[
              const SizedBox(height: Gap.m - 2),
              Material(
                color: context.colors.surface,
                shape: rucShape(Radii.card),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final b in _shown.skip(1))
                      RucListRow(
                        title: b.department,
                        meta: L10n.of(context).agendaDayTime(
                            formatDate(L10n.of(context), b.start), DateFormat.Hm().format(b.start)),
                        onTap: () => BookingSheet.open(context, b),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NextBooking extends StatelessWidget {
  const _NextBooking({required this.booking, required this.today});

  final HospitalBooking booking;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final ink = context.colors.inverse;
    final b = booking;
    final day = b.day == today
        ? l10n.hospitalToday
        : '${DateFormat.E(l10n.localeName).format(b.start)} ${formatDate(l10n, b.start)}';
    final small = t.rowMeta.copyWith(color: ink.textSecondary);
    return RucPressScale(
      scale: 0.97,
      child: Material(
        color: ink.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => BookingSheet.open(context, b),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.xl, vertical: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(b.department, style: t.rowTitle.copyWith(color: ink.textPrimary))),
                    const SizedBox(width: Gap.s),
                    Text(day, style: t.rowTitle.copyWith(color: ink.textSecondary)),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  DateFormat.Hm().format(b.start),
                  style: t.figureXL.copyWith(fontSize: 44, letterSpacing: -1, color: ink.textPrimary),
                ),
                const SizedBox(height: Gap.xs),
                Row(
                  children: [
                    Expanded(child: Text(l10n.hospitalSuggested, style: small)),
                    const SizedBox(width: Gap.s),
                    Text(l10n.hospitalPickUpBy(DateFormat.Hm().format(b.pickUpBy)), style: small),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 全院一周的号：一科一行、一天一列，每格上半是上午、下半是下午。绿的有号，空框是约满，空着是没放号。
class _Board extends StatelessWidget {
  const _Board({required this.board, required this.onTap});

  final HospitalBoard board;
  final ValueChanged<HospitalDepartment> onTap;

  static const _nameWidth = 86.0;
  static const _inset = EdgeInsets.only(left: 18, right: 14);

  Widget _row(Widget name, Iterable<Widget> cells) => Padding(
        padding: _inset,
        child: Row(
          children: [
            SizedBox(width: _nameWidth, child: name),
            for (final cell in cells)
              Expanded(child: Padding(padding: const EdgeInsets.only(left: Gap.xs), child: cell)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final weekday = DateFormat('EEEEE', l10n.localeName);
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.m - 2, pageInset, 0),
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.only(top: 14, bottom: Gap.s),
          child: Column(
            children: [
              ExcludeSemantics(
                child: _row(const SizedBox.shrink(), [
                  for (final d in board.dates)
                    DefaultTextStyle.merge(
                      textAlign: TextAlign.center,
                      child: Column(
                        children: [
                          for (final (text, style) in [
                            (weekday.format(d), t.cellMeta.copyWith(fontSize: 12, height: 16 / 12)),
                            ('${d.day}', t.figureS.copyWith(fontSize: 12, height: 16 / 12)),
                          ])
                            Text(
                              text,
                              maxLines: 1,
                              style: style.copyWith(color: board.released(d) ? c.textSecondary : c.textTertiary),
                            ),
                        ],
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 6),
              for (final d in board.departments)
                Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: _say(l10n, d),
                  onTap: () => onTap(d),
                  child: InkWell(
                    onTap: () => onTap(d),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 52),
                      child: Center(
                        child: _row(
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(d.name, style: t.rowTitle.copyWith(color: d.open ? null : c.textTertiary)),
                          ),
                          [
                            for (final date in board.dates)
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _half(c, d.openAt(date, HospitalHalf.morning)),
                                  const SizedBox(height: 3),
                                  _half(c, d.openAt(date, HospitalHalf.afternoon)),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _half(RucColors c, bool? open) => Container(
        height: 15,
        decoration: open == null
            ? null
            : ShapeDecoration(
                color: open ? c.available : null,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(Radii.mark),
                  side: open ? BorderSide.none : BorderSide(color: c.border, width: 1.5),
                ),
              ),
      );

  String _say(L10n l10n, HospitalDepartment d) {
    if (!d.open) return l10n.hospitalUnavailable(d.name);
    final weekday = DateFormat.E(l10n.localeName);
    return l10n.hospitalAvailable(
      d.name,
      [
        for (final date in board.dates)
          for (final half in HospitalHalf.values)
            if (d.openAt(date, half) ?? false) '${weekday.format(date)}${halfName(l10n, half)}',
      ].join(l10n.listSeparator),
    );
  }
}
