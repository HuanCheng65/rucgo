import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';
import 'card_format.dart';

/// 账单：某个月花在哪儿，以及近半年的走势。
class BillPage extends StatefulWidget {
  const BillPage({super.key, required this.app});

  final AppContext app;

  @override
  State<BillPage> createState() => _BillPageState();
}

class _Overview {
  const _Overview({required this.months, required this.totals});

  final List<String> months;
  final List<MonthlyTotal> totals;
}

class _BillPageState extends State<BillPage> {
  Loadable<_Overview> _overview = const Loading();
  Loadable<MonthlyBill> _month = const Loading();
  String? _selected;

  @override
  void initState() {
    super.initState();
    _loadOverview();
  }

  Future<void> _loadOverview() async {
    setState(() => _overview = const Loading());
    String? current;
    final next = await loadInto(() async {
      final months = await widget.app.smartcard.billMonths();
      current = months.current;
      return _Overview(
        months: months.months,
        totals: await widget.app.smartcard.monthlyTotals(months.months),
      );
    });
    if (!mounted) return;
    setState(() => _overview = next);
    if (current case final String month) _select(month);
  }

  Future<void> _select(String month) async {
    setState(() {
      _selected = month;
      _month = const Loading();
    });
    final next = await loadInto(() => widget.app.smartcard.monthlyBill(month));
    // 连点切月时，慢回来的旧月份不能盖掉新选的。
    if (mounted && _selected == month) setState(() => _month = next);
  }

  Future<void> _signIn(NeedsLogin<Object?> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _loadOverview();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: SafeArea(
        child: switch (_overview) {
          Loading() => Column(children: [
              CardPageHeader(title: l10n.cardBill),
              RucMessage.loading(),
            ]),
          NeedsLogin() && final state => Column(children: [
              CardPageHeader(title: l10n.cardBill),
              RucNeedsLogin(system: state.system, onSignIn: () => _signIn(state)),
            ]),
          Failed(error: final error) => Column(children: [
              CardPageHeader(title: l10n.cardBill),
              RucFailure(error: error, onRetry: _loadOverview),
            ]),
          Ready(value: final overview) => _body(context, l10n, overview),
        },
      ),
    );
  }

  Widget _body(BuildContext context, L10n l10n, _Overview overview) {
    final month = _selected ?? overview.months.last;
    final index = overview.months.indexOf(month);

    return ListView(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        CardPageHeader(
          title: l10n.billMonth(DateTime.parse('$month-01')),
          trailing: Row(
            children: [
              _StepButton(
                icon: Icons.chevron_left_rounded,
                tooltip: l10n.billPreviousMonth,
                onPressed:
                    index > 0 ? () => _select(overview.months[index - 1]) : null,
              ),
              const SizedBox(width: Gap.s - 2),
              _StepButton(
                icon: Icons.chevron_right_rounded,
                tooltip: l10n.billNextMonth,
                onPressed: index < overview.months.length - 1
                    ? () => _select(overview.months[index + 1])
                    : null,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: _Tile(
            child: switch (_month) {
              Loading() => RucMessage.loading(),
              NeedsLogin() && final state => RucNeedsLogin(
                  system: state.system, onSignIn: () => _signIn(state)),
              Failed(error: final error) =>
                RucFailure(error: error, onRetry: () => _select(month)),
              Ready(value: final bill) => _Breakdown(bill: bill),
            },
          ),
        ),
        const SizedBox(height: Gap.m - 2),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: _Tile(
            child: _Trend(
              months: overview.months,
              totals: overview.totals,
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
        padding: const EdgeInsets.all(Gap.xl + 2),
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: child,
      );
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return IconButton.filled(
      onPressed: onPressed,
      tooltip: tooltip,
      style: IconButton.styleFrom(
        backgroundColor: c.surface,
        foregroundColor: c.textPrimary,
        disabledBackgroundColor: c.surface.withValues(alpha: 0.5),
        fixedSize: const Size(44, 44),
      ),
      icon: Icon(icon),
    );
  }
}

class _Breakdown extends StatelessWidget {
  const _Breakdown({required this.bill});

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
        Text(yuanSign(bill.total), style: t.figureL.copyWith(fontSize: 44)),
        if (items.isEmpty) ...[
          const SizedBox(height: Gap.m),
          Text(l10n.billNothingSpent, style: t.body),
        ] else ...[
          const SizedBox(height: Gap.l + 2),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 12,
              child: Row(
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
          const SizedBox(height: Gap.l + 2),
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: palette[i % palette.length],
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(width: Gap.m),
                  Expanded(
                      child: Text(_short(items[i].category), style: t.rowTitle)),
                  Text(yuan(items[i].amount),
                      style: t.figureM.copyWith(fontSize: 15)),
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
        Text(l10n.billRecentMonths, style: t.cardTitle),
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
        borderRadius: BorderRadius.circular(Radii.inner),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(amount == 0 ? '' : '${(amount / 100).round()}',
                  style: t.figureM.copyWith(fontSize: 11.5, color: strong)),
              const SizedBox(height: 6),
              Container(
                height: height,
                decoration: BoxDecoration(
                  color: selected
                      ? colors.textPrimary
                      : (amount == 0 ? colors.border : colors.textTertiary
                          .withValues(alpha: 0.45)),
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              const SizedBox(height: Gap.s),
              Text(month,
                  style: t.rowMeta.copyWith(
                      color: strong,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }
}
