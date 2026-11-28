import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';
import 'card_format.dart';

/// 流水：按天分组，每组标出当天的净额。
///
/// 接口不分页、一次给全区间，网页把区间限在 6 个月以内。这里一个月一个月往前取：
/// 打开时只取本月，到底了再要上一个月。
class TradesPage extends StatefulWidget {
  const TradesPage({super.key, required this.app});

  final AppContext app;

  @override
  State<TradesPage> createState() => _TradesPageState();
}

class _TradesPageState extends State<TradesPage> {
  /// 网页的上限，再往前服务端未必给。
  static const _maxMonthsBack = 6;

  TradeKind _kind = TradeKind.all;

  /// 已经取回的月份数，从本月算起。
  int _months = 1;

  Loadable<List<Trade>> _trades = const Loading();
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  DateTime get _today => DateTime.now();

  /// 从本月往前第 [back] 个月的头一天。
  DateTime _monthStart(int back) => DateTime(_today.year, _today.month - back);

  Future<List<Trade>> _fetch(int back) {
    final from = _monthStart(back);
    final to = back == 0
        ? _today
        : DateTime(from.year, from.month + 1, 0);
    return widget.app.smartcard.trades(from: from, to: to, kind: _kind);
  }

  Future<void> _reload() async {
    setState(() {
      _months = 1;
      _trades = const Loading();
    });
    final next = await loadInto(() => _fetch(0));
    if (mounted) setState(() => _trades = next);
  }

  Future<void> _more() async {
    final current = _trades;
    if (current is! Ready<List<Trade>>) return;
    setState(() => _loadingMore = true);
    final next = await loadInto(() => _fetch(_months));
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      switch (next) {
        case Ready(value: final older):
          _months++;
          _trades = Ready([...current.value, ...older]);
        default:
          // 更早那一个月没取到，已经显示的不能丢；把失败显示出来。
          _trades = next;
      }
    });
  }

  void _pick(TradeKind kind) {
    if (kind == _kind) return;
    _kind = kind;
    _reload();
  }

  Future<void> _signIn(NeedsLogin<List<Trade>> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: CardPageHeader(title: l10n.tradesTitle)),
            SliverToBoxAdapter(child: _KindFilter(selected: _kind, onPick: _pick)),
            ...switch (_trades) {
              Loading() => [SliverToBoxAdapter(child: RucMessage.loading())],
              NeedsLogin() && final state => [
                  SliverToBoxAdapter(
                    child: RucNeedsLogin(
                        system: state.system, onSignIn: () => _signIn(state)),
                  ),
                ],
              Failed(error: final error) => [
                  SliverToBoxAdapter(
                      child: RucFailure(error: error, onRetry: _reload)),
                ],
              Ready(value: final trades) => [
                  ..._days(context, trades),
                  SliverToBoxAdapter(child: _footer(l10n, trades.isEmpty)),
                ],
            },
          ],
        ),
      ),
    );
  }

  List<Widget> _days(BuildContext context, List<Trade> trades) {
    final byDay = <DateTime, List<Trade>>{};
    for (final trade in trades) {
      final day = DateTime(trade.at.year, trade.at.month, trade.at.day);
      (byDay[day] ??= []).add(trade);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    return [
      for (final day in days)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.s, Gap.l + 2, Gap.s, Gap.s),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(l10n.tradesDay(day),
                            style: t.cardTitle.copyWith(
                                fontSize: 14, color: c.textSecondary)),
                      ),
                      Text(
                        signedYuan(byDay[day]!
                            .fold<int>(0, (sum, trade) => sum + trade.amount)),
                        style: t.figureM.copyWith(
                            fontSize: 14, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Column(
                    children: [
                      for (final trade in byDay[day]!)
                        TradeRow(trade: trade, showDate: false),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  Widget _footer(L10n l10n, bool empty) {
    final canGoBack = _months < _maxMonthsBack;
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, Gap.xxl),
      child: Column(
        children: [
          if (empty) RucMessage(text: l10n.tradesEmptyMonth),
          if (canGoBack)
            RucPillButton(
              label: l10n.tradesEarlier,
              busy: _loadingMore,
              onPressed: _more,
            ),
        ],
      ),
    );
  }
}

class _KindFilter extends StatelessWidget {
  const _KindFilter({required this.selected, required this.onPick});

  final TradeKind selected;
  final ValueChanged<TradeKind> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    String label(TradeKind kind) => switch (kind) {
          TradeKind.all => l10n.tradeKindAll,
          TradeKind.spending => l10n.tradeKindSpending,
          TradeKind.topUp => l10n.tradeKindTopUp,
          TradeKind.subsidy => l10n.tradeKindSubsidy,
          TradeKind.transfer => l10n.tradeKindTransfer,
        };

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Row(
        children: [
          for (final kind in TradeKind.values)
            Padding(
              padding: const EdgeInsets.only(right: Gap.s),
              child: Material(
                color: kind == selected ? c.textPrimary : c.surface,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onPick(kind),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: Gap.l, vertical: 10),
                    child: Text(
                      label(kind),
                      style: context.type.cardTitle.copyWith(
                          fontSize: 14,
                          color: kind == selected ? c.surface : c.textPrimary),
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

/// 一笔流水。校园卡页与流水页共用。
class TradeRow extends StatelessWidget {
  const TradeRow({super.key, required this.trade, this.showDate = true});

  final Trade trade;

  /// 在按天分组的列表里，日期已经在组标题上了，行里只给时刻。
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final when = showDate
        ? l10n.tradeWhen(trade.at, trade.at)
        : DateFormat.Hm().format(trade.at);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l + 2, vertical: Gap.m),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration:
                BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
            child: Icon(_icon(trade), size: 20, color: c.textPrimary),
          ),
          const SizedBox(width: Gap.m + 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(trade.merchant,
                    style: t.cardTitle.copyWith(fontSize: 15.5),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(when, style: t.rowMeta.copyWith(color: c.textSecondary)),
              ],
            ),
          ),
          const SizedBox(width: Gap.s),
          Text(signedYuan(trade.amount),
              style: t.figureM.copyWith(
                  fontSize: 16,
                  color: trade.amount > 0 ? c.positive : c.textPrimary)),
        ],
      ),
    );
  }

  /// 按商户名认类别。接口没有类别字段，账单里的「餐饮／淋浴／商超／上网」是另算
  /// 的；这里只为一眼区分，认不出的给一个通用的。
  static IconData _icon(Trade trade) {
    if (trade.amount > 0) return Icons.south_rounded;
    final name = trade.merchant;
    if (name.contains('浴') || name.contains('水')) return Icons.water_drop_outlined;
    if (name.contains('网费')) return Icons.wifi_rounded;
    if (name.contains('电')) return Icons.bolt_rounded;
    if (name.contains('厅') || name.contains('食堂') || name.contains('园')) {
      return Icons.restaurant_rounded;
    }
    return Icons.receipt_long_outlined;
  }
}
