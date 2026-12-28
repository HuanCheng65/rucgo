import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import 'card_format.dart';

/// 账单：某个月花在哪儿，以及近半年的走势。
class BillPage extends ConsumerStatefulWidget {
  const BillPage({super.key});

  @override
  ConsumerState<BillPage> createState() => _BillPageState();
}

class _BillPageState extends ConsumerState<BillPage> {
  /// 用户选的月份；没选过就是账单接口说的当前月。
  String? _selected;

  void _select(String month) {
    if (month == _selected) return;
    HapticFeedback.selectionClick();
    setState(() => _selected = month);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final overview = ref.watch(billOverviewProvider);
    return Scaffold(
      body: RucSwitcher(
        child: KeyedSubtree(
          key: ValueKey(overview.showsValue),
          child: overview.showsValue
              ? _body(context, l10n, overview.requireValue)
              : RucPage(
                  title: l10n.cardBill,
                  children: [
                    RucAsync(
                      value: overview,
                      onRetry: () => ref.invalidate(billOverviewProvider),
                      data: (_) => const SizedBox.shrink(),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, L10n l10n, BillOverview overview) {
    final month = _selected ?? overview.current;
    // 连点切月时，各月是各自的一份，慢回来的旧月份盖不掉新选的。
    final bill = ref.watch(monthlyBillProvider(month));
    final index = overview.months.indexOf(month);

    return RucPage(
      title: l10n.billMonth(DateTime.parse('$month-01')),
      onRefresh: () async {
        ref
          ..invalidate(billOverviewProvider)
          ..invalidate(monthlyBillProvider(month));
        await Future.wait<void>([
          ref.read(billOverviewProvider.future).then((_) {}, onError: (Object _) {}),
          ref.read(monthlyBillProvider(month).future).then((_) {}, onError: (Object _) {}),
        ]);
      },
      actions: [
        RucBarAction(
          icon: Icons.chevron_left_rounded,
          tooltip: l10n.billPreviousMonth,
          onPressed:
              index > 0 ? () => _select(overview.months[index - 1]) : null,
        ),
        RucBarAction(
          icon: Icons.chevron_right_rounded,
          tooltip: l10n.billNextMonth,
          onPressed: index < overview.months.length - 1
              ? () => _select(overview.months[index + 1])
              : null,
        ),
      ],
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: _Tile(
            child: RucAsync(
              resize: true,
              value: bill,
              onRetry: () => ref.invalidate(monthlyBillProvider(month)),
              // 换月时合计滚过去，看得出比刚才那个月多还是少；明细整块换。
              data: (bill) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: RucNumberText(yuanSign(bill.total), value: bill.total, style: context.type.figureXL),
                  ),
                  RucSwitcher(
                    fast: true,
                    resize: true,
                    child: _Breakdown(key: ValueKey(month), bill: bill),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: Gap.m),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: _Tile(
            child: _Trend(
              months: overview.months,
              // 近半年是另一个接口给的，与账单可能差几分钱：选中的这个月以账单为准。
              totals: [
                for (final total in overview.totals)
                  if (total.month != month) total,
                if (bill.value case final bill?)
                  MonthlyTotal(month: month, amount: bill.total)
                else
                  ...overview.totals.where((total) => total.month == month),
              ],
              selected: month,
              onSelect: _select,
            ),
          ),
        ),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(Gap.xl),
        decoration: ShapeDecoration(
          color: context.colors.surface,
          shape: rucShape(Radii.card),
        ),
        child: child,
      );
}

class _Breakdown extends StatelessWidget {
  const _Breakdown({super.key, required this.bill});

  final MonthlyBill bill;

  /// 分类条的颜色按位置给，不按类别名给：类别是服务端定的，名字随时可能多一个。
  static List<Color> _palette(RucColors c) => [
        c.cardSurface,
        c.water,
        c.courses[4].text,
        c.courses[15].text,
        c.textTertiary,
      ];

  /// 「餐饮消费」→「餐饮」。四个类别都以「消费」结尾，留着只是重复。
  static String _short(String category) => category.endsWith('消费')
      ? category.substring(0, category.length - 2)
      : category;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final palette = _palette(c);
    final items = [for (final item in bill.items) if (item.amount > 0) item];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (items.isEmpty) ...[
          const SizedBox(height: Gap.m),
          Text(l10n.billNothingSpent, style: t.body),
        ] else ...[
          const SizedBox(height: Gap.l),
          ClipRSuperellipse(
            borderRadius: BorderRadius.circular(Radii.mark),
            child: SizedBox(
              height: 12,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0) const SizedBox(width: 3),
                    Expanded(
                      flex: items[i].amount,
                      child: ColoredBox(color: palette[i % palette.length]),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: Gap.l),
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.s),
              child: Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: ShapeDecoration(
                      color: palette[i % palette.length],
                      shape: rucShape(Radii.mark),
                    ),
                  ),
                  const SizedBox(width: Gap.m),
                  Expanded(
                      child: Text(_short(items[i].category), style: t.rowTitle)),
                  Text(yuan(items[i].amount),
                      style: t.figureS),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

/// 近半年每月支出，点一根柱子就切到那个月。
class _Trend extends StatelessWidget {
  const _Trend({
    required this.months,
    required this.totals,
    required this.selected,
    required this.onSelect,
  });

  final List<String> months;
  final List<MonthlyTotal> totals;
  final String selected;
  final ValueChanged<String> onSelect;

  static const _barArea = 110.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final byMonth = {for (final total in totals) total.month: total.amount};
    final max = byMonth.values.fold<int>(0, (m, v) => v > m ? v : m);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.billRecentMonths, style: t.label),
        const SizedBox(height: Gap.l),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final month in months)
              Expanded(
                child: _Bar(
                  month: l10n.billMonth(DateTime.parse('$month-01')),
                  amount: byMonth[month] ?? 0,
                  height: max == 0
                      ? 4.0
                      : ((byMonth[month] ?? 0) / max * _barArea)
                          .clamp(4.0, _barArea)
                          .toDouble(),
                  selected: month == selected,
                  onTap: () => onSelect(month),
                  colors: c,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.month,
    required this.amount,
    required this.height,
    required this.selected,
    required this.onTap,
    required this.colors,
  });

  final String month;
  final int amount;
  final double height;
  final bool selected;
  final VoidCallback onTap;
  final RucColors colors;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final strong = selected ? colors.textPrimary : colors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      label: '$month ${yuan(amount)}',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        customBorder: rucShape(Radii.inner),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(amount == 0 ? '' : '${(amount / 100).round()}',
                  style: t.figureS.copyWith(fontSize: 12, color: strong)),
              const SizedBox(height: Gap.xs),
              AnimatedContainer(
                duration: Motion.of(context, Motion.enter),
                curve: Motion.enterCurve,
                height: height,
                decoration: ShapeDecoration(
                  color: selected
                      ? colors.textPrimary
                      : (amount == 0
                          ? colors.border
                          : colors.textTertiary.withValues(alpha: 0.45)),
                  shape: rucShape(Radii.inner),
                ),
              ),
              const SizedBox(height: Gap.s),
              AnimatedDefaultTextStyle(
                duration: Motion.enter,
                curve: Motion.enterCurve,
                style: selected
                    ? t.label.copyWith(color: colors.textPrimary)
                    : t.rowMeta.copyWith(color: colors.textSecondary),
                child: Text(month),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
