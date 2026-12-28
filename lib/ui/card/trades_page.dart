import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/near_end.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/blocks.dart';
import '../../plugins/ui.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import 'card_format.dart';

/// 流水：按天分组，每组标出当天的净额。
///
/// 接口不分页、一次给全区间，网页把区间限在 6 个月以内。这里一个月一个月往前取：
/// 打开时只取本月，快翻到底就接着取上一个月；这个月没有流水（月初常见）也一样。每个月是 [monthTradesProvider] 的一份，
/// 本月那份与校园卡页共用。
class TradesPage extends ConsumerStatefulWidget {
  const TradesPage({super.key});

  @override
  ConsumerState<TradesPage> createState() => _TradesPageState();
}

class _TradesPageState extends ConsumerState<TradesPage> {
  /// 网页的上限，再往前服务端未必给。
  static const _maxMonths = 6;

  TradeKind _kind = TradeKind.all;

  /// 要显示的月份数，从本月算起。
  int _months = 1;

  void _pick(TradeKind kind) {
    if (kind == _kind) return;
    setState(() {
      _kind = kind;
      _months = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final first = thisMonth();

    // 从本月往前接：取到了的月份连成一串，第一个还没取到（或取失败）的月份停在
    // 那里显示它的状态。更早一个月失败时，已经显示的不丢。
    final trades = <Trade>[];
    Widget? pending;
    for (var back = 0; back < _months; back++) {
      final key = (DateTime(first.year, first.month - back), _kind);
      final month = ref.watch(monthTradesProvider(key));
      if (month.showsValue) {
        trades.addAll(month.requireValue);
        continue;
      }
      pending = RucAsync(
        value: month,
        onRetry: () => ref.invalidate(monthTradesProvider(key)),
        data: (_) => const SizedBox.shrink(),
      );
      break;
    }

    return Scaffold(
      body: RucPage(
        title: l10n.tradesTitle,
        onRefresh: () async {
          ref.invalidate(monthTradesProvider);
          await Future.wait([
            for (var back = 0; back < _months; back++)
              ref
                  .read(monthTradesProvider((DateTime(first.year, first.month - back), _kind)).future)
                  .then((_) {}, onError: (Object _) {}),
          ]);
        },
        slivers: [
          SliverToBoxAdapter(child: _KindFilter(selected: _kind, onPick: _pick)),
          // 换一种类型是另一份流水：取到了整份淡进来。往前接的月份直接接在后面。
          if (trades.isNotEmpty)
            _FadeInSliver(key: ValueKey(_kind), sliver: SliverMainAxisGroup(slivers: _days(context, trades))),
          SliverToBoxAdapter(
            // 上一个月还没回来、或者取失败了（要点重试）时不再往前要。
            child: RucNearEnd(
              onReach: pending == null && _months < _maxMonths
                  ? () => setState(() => _months++)
                  : null,
              // 到了最后一个月才淡：前几个月 [RucNearEnd] 要量这一块的高度，留着淡出的旧内容会
              // 量错。
              child: _months < _maxMonths
                  ? pending ?? const SizedBox.shrink()
                  : RucSwitcher(child: pending ?? _end(context, trades.isEmpty)),
            ),
          ),
        ],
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
                            style: t.label),
                      ),
                      Text(
                        signedYuan(byDay[day]!
                            .fold<int>(0, (sum, trade) => sum + trade.amount)),
                        style: t.figureS.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                  decoration: ShapeDecoration(
                    color: c.surface,
                    shape: rucShape(Radii.card),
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

  /// 能取的几个月都取完了。
  Widget _end(BuildContext context, bool empty) {
    final l10n = L10n.of(context);
    if (empty) return RucMessage(text: l10n.tradesEmptyAll);
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, Gap.xxl),
      child: Text(
        l10n.tradesEnd,
        textAlign: TextAlign.center,
        style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
      ),
    );
  }
}

/// 一建出来就淡入的一段列表。淡完不留透明度那一层。
class _FadeInSliver extends StatefulWidget {
  const _FadeInSliver({super.key, required this.sliver});

  final Widget sliver;

  @override
  State<_FadeInSliver> createState() => _FadeInSliverState();
}

class _FadeInSliverState extends State<_FadeInSliver> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter)..forward();
  late final _opacity = CurvedAnimation(parent: _controller, curve: Motion.enterCurve);

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SliverFadeTransition(opacity: _opacity, sliver: widget.sliver);
}

class _KindFilter extends StatelessWidget {
  const _KindFilter({required this.selected, required this.onPick});

  final TradeKind selected;
  final ValueChanged<TradeKind> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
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
              child: RucChip(
                label: label(kind),
                selected: kind == selected,
                onPressed: () => onPick(kind),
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

    Widget row(PluginItem<Trade> item) => Padding(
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
                item.withAfterTitle(
                  Text(item.text('merchant', trade.merchant),
                      style: item.title(t.rowTitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(height: 2),
                Text(when, style: t.rowMeta.copyWith(color: c.textSecondary)),
                item.belowInfo(),
              ],
            ),
          ),
          const SizedBox(width: Gap.s),
          Text(signedYuan(trade.amount),
              style: t.figureS.copyWith(
                  color: trade.amount > 0 ? c.positive : c.textPrimary)),
        ],
      ),
    );
    return PluginWrap.item(
      point: cardTradeBlock,
      rowInset: Gap.l + 2,
      data: trade,
      builder: (_, item) => row(item),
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
