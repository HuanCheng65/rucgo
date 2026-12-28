import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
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
          RucMaybe(child: _RefreshFailure.of(view)),
          RucSwitcher(
            child: record == null
                ? _NoRecord(view: view)
                : record.payouts.isEmpty
                    ? RucMessage(text: l10n.incomeEmpty)
                    : _income(l10n, record.payouts),
          ),
        ],
      ),
    );
  }

  Widget _income(L10n l10n, List<PayoutMonth> months) {
    final selected = months.firstWhere(
      (m) => (m.year, m.month) == _selected,
      orElse: () => months.first,
    );
    final month = (selected.year, selected.month);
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
                RucSwitcher(
                  fast: true,
                  alignment: Alignment.topLeft,
                  child: Text(l10n.incomeMonthNet(selected.year, selected.month),
                      key: ValueKey(month), style: t.label),
                ),
                const SizedBox(height: Gap.s),
                // 换月时合计滚过去，看得出比刚才那个月多还是少。
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: RucNumberText(yuanSign(selected.net), value: selected.net, style: t.figureXL),
                ),
                const SizedBox(height: Gap.xs),
                RucSwitcher(
                  fast: true,
                  alignment: Alignment.topLeft,
                  child: Text(
                    selected.tax == 0
                        ? l10n.incomeGross(yuanSign(selected.gross))
                        : l10n.incomeGrossAndTax(
                            yuanSign(selected.gross), yuanSign(selected.tax)),
                    key: ValueKey(month),
                    style: t.rowMeta,
                  ),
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
        RucSwitcher(
          fast: true,
          resize: true,
          child: Column(
            key: ValueKey(month),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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

  showRucSheet<void>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: payout.name,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.incomeFieldNet, style: t.label),
              const SizedBox(height: Gap.xs),
              Text(yuanSign(payout.net), style: t.figureL),
            ],
          ),
        ),
        RucSheetGroup(children: [
          for (final (label, value) in amounts) RucSheetFact(label: label, value: value, valueStyle: t.figureS),
        ]),
        RucSheetGroup(children: [
          for (final (label, value) in facts) RucSheetFact(label: label, value: value),
        ]),
      ],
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
          RucMaybe(child: _RefreshFailure.of(view)),
          RucSwitcher(
            child: record == null
                ? _NoRecord(view: view)
                : record.fees.isEmpty
                    ? RucMessage(text: l10n.feesEmpty)
                    : _Fees(fees: record.fees, now: DateTime.now()),
          ),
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
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: RucNumberText(yuanSign(dueNow), value: dueNow, style: t.figureXL),
                ),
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
    if (!view.stale || record == null) return const RucMaybe(child: null);
    final l10n = L10n.of(context);
    final updated = formatUpdated(l10n, record.fetchedAt);
    return RucMaybe(
      child: Container(
        alignment: Alignment.topLeft,
        padding: const EdgeInsets.only(top: Gap.xs),
        child: Text(
          view.refresh?.error is CampusNetworkOnly
              ? '${l10n.financeCampusOnly} · $updated'
              : updated,
          style: context.type.rowMeta,
        ),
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
  Widget build(BuildContext context) => RucSwitcher(
        child: switch (view.refresh) {
          AsyncError(:final error) when !view.refreshing =>
            _FailureBlock(error: error),
          _ => RucMessage.loading(),
        },
      );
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
    messenger.showRucSnackBar(l10n.errorCopied);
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
              // 一年十二根柱子时一根只有二十来宽，「12月」放不下，会被折成竖排逐字
              // 换行，柱子也跟着高低错开（2026-12-01 内测截图）。多于半年只写数字，
              // 上面那行「2026年9月实发」已经说了这是月份；读屏照旧念全称。
              label: months.length > 6
                  ? '${month.month}'
                  : l10n.incomeMonthShort(month.month),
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              // 月份少时一根柱子会被撑成一大块，宽度封顶。
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.enter),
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
            ),
            const SizedBox(height: Gap.s),
            // 标签不受柱子两侧留白的挤占，且永远只占一行：放不下也不折行。折了行
            // 各列高度不一，柱子的底边就对不齐了。
            AnimatedDefaultTextStyle(
              duration: Motion.enter,
              curve: Motion.enterCurve,
              style: type.rowMeta.copyWith(
                  color: strong,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500),
              child: Text(label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible),
            ),
          ],
        ),
      ),
    );
  }
}
