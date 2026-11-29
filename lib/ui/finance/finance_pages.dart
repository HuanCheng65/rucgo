import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/finance.dart';
import '../../systems/finance/finance.dart';
import '../../systems/finance/finance_repository.dart';
import '../async_view.dart';
import '../card/card_format.dart';
import '../failure.dart';
import '../format.dart';

/// 收入：奖学金、助学金、助教津贴、劳务费，按申报月份看。
///
/// 主角是选中那个月的实发合计，下面一排柱子切月，再下面是那个月的每一笔。来这里
/// 最常问的是「这个月发了多少、是哪几笔」。
class IncomePage extends ConsumerStatefulWidget {
  const IncomePage({super.key});

  @override
  ConsumerState<IncomePage> createState() => _IncomePageState();
}

class _IncomePageState extends ConsumerState<IncomePage> {
  /// 用户点过的月份；没点过就是最近的那个月。
  (int, int)? _selected;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final view = ref.watch(financeProvider);
    final record = view.record;

    return Scaffold(
      body: RucPage(
        title: l10n.incomeTitle,
        header: _StaleCaption(view: view),
        onRefresh: () => ref.read(financeProvider.notifier).load(),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          ?_RefreshFailure.of(view),
          if (record == null)
            _NoRecord(view: view)
          else if (record.payouts.isEmpty)
            RucMessage(text: l10n.incomeEmpty)
          else
            _income(l10n, record.payouts),
        ],
      ),
    );
  }

  Widget _income(L10n l10n, List<PayoutMonth> months) {
    final selected = months.firstWhere(
      (m) => (m.year, m.month) == _selected,
      orElse: () => months.first,
    );
    final t = context.type;
    final now = DateTime.now();
    // 当月申报的到月末才汇总发放，此前的数字学校说仅供参考。
    final provisional = selected.year == now.year && selected.month == now.month;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: _Tile(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.incomeMonthNet(selected.year, selected.month),
                    style: t.label),
                const SizedBox(height: Gap.s),
                Text(yuanSign(selected.net), style: t.figureXL),
                const SizedBox(height: Gap.xs),
                Text(
                  selected.tax == 0
                      ? l10n.incomeGross(yuanSign(selected.gross))
                      : l10n.incomeGrossAndTax(
                          yuanSign(selected.gross), yuanSign(selected.tax)),
                  style: t.rowMeta,
                ),
                if (months.length > 1) ...[
                  const SizedBox(height: Gap.xl),
                  _Trend(
                    // 柱子从早到晚排，最多一年。
                    months: months.take(12).toList().reversed.toList(),
                    selected: selected,
                    onSelect: (m) => setState(() => _selected = (m.year, m.month)),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: Gap.l),
        for (final (i, payout) in selected.payouts.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == selected.payouts.length - 1,
            // 一行只说三件事：为什么发、哪一类哪天录的、到手多少。应发、税额、
            // 经费项目全名与摘要点开看。
            child: RucListRow(
              title: payout.name,
              meta: l10n.incomeRowMeta(payout.category, payout.recordedOn),
              trailing: Text(yuan(payout.net), style: t.figureS),
              onTap: () => _showPayout(context, payout),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.l, pageInset + Gap.xs, 0),
          child: Text(
            provisional ? l10n.incomeProvisional : l10n.incomeNote,
            style: t.rowMeta,
          ),
        ),
      ],
    );
  }

}

/// 一笔发放的全部内容。
///
/// 主角是实发；下面先列钱怎么从应发算到实发，再列这笔钱的出处。
void _showPayout(BuildContext context, Payout payout) {
  final l10n = L10n.of(context);
  final c = context.colors;
  final t = context.type;
  final amounts = [
    (l10n.incomeFieldGross, yuanSign(payout.gross)),
    if (payout.tax > 0) (l10n.incomeFieldTax, yuanSign(-payout.tax)),
    if (payout.deduction > 0) (l10n.incomeFieldDeduction, yuanSign(-payout.deduction)),
  ];
  final facts = [
    (l10n.incomeFieldCategory, payout.category),
    if (payout.project.isNotEmpty) (l10n.incomeFieldProject, payout.project),
    if (payout.summary.isNotEmpty) (l10n.incomeFieldSummary, payout.summary),
    (l10n.incomeFieldFiled, l10n.incomeFiledMonth(payout.year, payout.month)),
    (l10n.incomeFieldRecorded, l10n.incomeRecordedOn(payout.recordedOn)),
  ];

  Widget line((String, String) pair, TextStyle valueStyle, {bool end = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: Gap.xs + 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 88, child: Text(pair.$1, style: t.rowMeta)),
            Expanded(
              child: Text(pair.$2,
                  style: valueStyle, textAlign: end ? TextAlign.end : TextAlign.start),
            ),
          ],
        ),
      );

  showRucSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: c.surface,
    builder: (sheet) => SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.85),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(
              pageInset, Gap.xl, pageInset, Gap.xl),
          children: [
            Text(payout.name, style: t.heading),
            const SizedBox(height: Gap.l),
            Text(l10n.incomeFieldNet, style: t.label),
            const SizedBox(height: Gap.xs),
            Text(yuanSign(payout.net), style: t.figureL),
            const SizedBox(height: Gap.m),
            for (final pair in amounts) line(pair, t.figureS, end: true),
            const SizedBox(height: Gap.m),
            Divider(height: 1, color: c.surfaceMuted),
            const SizedBox(height: Gap.m),
            for (final pair in facts) line(pair, t.body),
          ],
        ),
      ),
    ),
  );
}

/// 缴费：各收费年度的学费、住宿费，应收、实收与欠费。
///
/// 不算「现在该交多少」：学校的欠费把以后年度的也算在内，而那些按学校的说法自该
/// 学年 8 月起才缴纳。照学校的逐年列出，附上它的说明。
class FeesPage extends ConsumerWidget {
  const FeesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final view = ref.watch(financeProvider);
    final record = view.record;

    return Scaffold(
      body: RucPage(
        title: l10n.feesTitle,
        header: _StaleCaption(view: view),
        onRefresh: () => ref.read(financeProvider.notifier).load(),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          ?_RefreshFailure.of(view),
          if (record == null)
            _NoRecord(view: view)
          else if (record.fees.isEmpty)
            RucMessage(text: l10n.feesEmpty)
          else
            _Fees(fees: record.fees, now: DateTime.now()),
        ],
      ),
    );
  }
}

class _Fees extends StatelessWidget {
  const _Fees({required this.fees, required this.now});

  final List<FeeItem> fees;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final years = <int, List<FeeItem>>{};
    for (final fee in fees) {
      years.putIfAbsent(fee.year, () => []).add(fee);
    }

    final dueNow = owedBy(fees, now);
    final booked = fees.fold(0, (sum, f) => sum + f.owed);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: _Tile(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.feesDueNow, style: t.label),
                const SizedBox(height: Gap.s),
                Text(yuanSign(dueNow), style: t.figureXL),
                // 学校账面上的欠费与上面的数不同时才说：那时差的就是以后学年的。
                if (booked != dueNow) ...[
                  const SizedBox(height: Gap.xs),
                  Text(l10n.feesBooked(yuanSign(booked)), style: t.rowMeta),
                ],
              ],
            ),
          ),
        ),
        for (final MapEntry(key: year, value: items) in years.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset + Gap.xs, Gap.s),
            child: Text(l10n.feesYear(year), style: t.label),
          ),
          for (final (i, fee) in items.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == items.length - 1,
              child: RucListRow(
                title: fee.item,
                meta: [
                  l10n.feesDue(yuanSign(fee.due)),
                  l10n.feesPaid(yuanSign(fee.paid)),
                  if (fee.waived > 0) l10n.feesWaived(yuanSign(fee.waived)),
                  if (fee.refunded > 0) l10n.feesRefunded(yuanSign(fee.refunded)),
                ].join(' · '),
                trailing: fee.owed == 0
                    ? Text(l10n.feesSettled,
                        style: t.rowMeta.copyWith(color: c.positive))
                    : fee.payableBy(now)
                        ? Text(l10n.feesOwed(yuanSign(fee.owed)),
                            style: t.rowTitle.copyWith(color: c.warning))
                        : Text(l10n.feesFrom(fee.year), style: t.rowMeta),
              ),
            ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.l, pageInset + Gap.xs, 0),
          child: Text(l10n.feesNote, style: t.rowMeta),
        ),
      ],
    );
  }
}

/// 标题底下那句注脚：屏幕上这份没能更新时，说它是什么时候的、为什么没更新。
class _StaleCaption extends StatelessWidget {
  const _StaleCaption({required this.view});

  final FinanceView view;

  @override
  Widget build(BuildContext context) {
    final record = view.record;
    if (!view.stale || record == null) return const SizedBox.shrink();
    final l10n = L10n.of(context);
    final updated = formatUpdated(l10n, record.fetchedAt);
    return Padding(
      padding: const EdgeInsets.only(top: Gap.xs),
      child: Text(
        view.refresh?.error is CampusNetworkOnly
            ? '${l10n.financeCampusOnly} · $updated'
            : updated,
        style: context.type.rowMeta,
      ),
    );
  }
}

/// 手上有一份旧的、但这次刷新失败时，要人动手的那几种。
///
/// 不在校园网与没网不进这里：标题下的注脚已经说了。其余的原样显示——看不到原文就
/// 查不出来。
class _RefreshFailure {
  static Widget? of(FinanceView view) {
    if (view.record == null) return null;
    return switch (view.refresh) {
      AsyncError(error: CampusNetworkOnly()) => null,
      AsyncError(:final error) when isOffline(error) => null,
      AsyncError(:final error) => _FailureBlock(error: error),
      _ => null,
    };
  }
}

/// 一份都还没有时整页显示什么。
class _NoRecord extends StatelessWidget {
  const _NoRecord({required this.view});

  final FinanceView view;

  @override
  Widget build(BuildContext context) => switch (view.refresh) {
        AsyncError(:final error) when !view.refreshing =>
          _FailureBlock(error: error),
        _ => RucMessage.loading(),
      };
}

class _FailureBlock extends ConsumerWidget {
  const _FailureBlock({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    void retry() => ref.read(financeProvider.notifier).load();
    return switch (error) {
      CampusNetworkOnly() => RucMessage(
          icon: Icons.lan_outlined,
          text: l10n.financeCampusOnly,
          detail: l10n.financeCampusOnlyDetail,
          actionLabel: l10n.actionRetry,
          onAction: retry,
          secondaryLabel: l10n.actionCopyError,
          onSecondary: () => _copy(context, l10n),
        ),
      SessionExpired(:final RemoteSystem system) && final expired =>
        RucNeedsLogin(
          system: system,
          secondFactor: expired is SecondFactorRequired,
          onSignIn: () => signIn(context, ref, system),
        ),
      _ => RucFailure(error: error, onRetry: retry),
    };
  }

  Future<void> _copy(BuildContext context, L10n l10n) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: '$error'));
    messenger.showSnackBar(SnackBar(content: Text(l10n.errorCopied)));
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(Gap.xl + 2),
        decoration: ShapeDecoration(
          color: context.colors.surface,
          shape: rucShape(Radii.card),
        ),
        child: child,
      );
}

/// 每月实发，点一根柱子就切到那个月。与账单页的走势是同一个画法。
class _Trend extends StatelessWidget {
  const _Trend({
    required this.months,
    required this.selected,
    required this.onSelect,
  });

  final List<PayoutMonth> months;
  final PayoutMonth selected;
  final ValueChanged<PayoutMonth> onSelect;

  static const _barArea = 96.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final max = months.fold<int>(0, (m, month) => month.net > m ? month.net : m);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final month in months)
          Expanded(
            child: _Bar(
              label: l10n.incomeMonthShort(month.month),
              semantics: '${l10n.incomeMonthNet(month.year, month.month)} '
                  '${yuanSign(month.net)}',
              height: max <= 0
                  ? 4.0
                  : (month.net / max * _barArea).clamp(4.0, _barArea).toDouble(),
              selected: identical(month, selected),
              onTap: () => onSelect(month),
              colors: c,
              type: t,
            ),
          ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.label,
    required this.semantics,
    required this.height,
    required this.selected,
    required this.onTap,
    required this.colors,
    required this.type,
  });

  final String label;
  final String semantics;
  final double height;
  final bool selected;
  final VoidCallback onTap;
  final RucColors colors;
  final RucTypography type;

  static const _maxWidth = 36.0;

  @override
  Widget build(BuildContext context) {
    final strong = selected ? colors.textPrimary : colors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      label: semantics,
      excludeSemantics: true,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        customBorder: rucShape(Radii.inner),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 月份少时一根柱子会被撑成一大块，宽度封顶。
              AnimatedContainer(
                duration: Motion.enter,
                curve: Motion.enterCurve,
                height: height,
                constraints: const BoxConstraints(maxWidth: _maxWidth),
                decoration: BoxDecoration(
                  color: selected
                      ? colors.textPrimary
                      : colors.textTertiary.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              const SizedBox(height: Gap.s),
              Text(label,
                  style: type.rowMeta.copyWith(
                      color: strong,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }
}
