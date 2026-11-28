import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';
import 'bill_page.dart';
import 'card_format.dart';
import 'card_more_sheet.dart';
import 'electricity_page.dart';
import 'pay_code_page.dart';
import 'trades_page.dart';
import 'water_code_sheet.dart';

/// 「校园卡」标签页。
///
/// 主次按使用频率排：余额与宿舍电量（可横滑的两张）→ 付款码 → 用水码、账单、电费
/// 与全部 → 本月流水。挂失、限额这类低频的收在「全部」里，不占版面。
///
/// 三块各取各的：余额、电量、流水分属不同接口，一块失败不该拖着另外两块。
class CardPage extends StatefulWidget {
  const CardPage({super.key, required this.app});

  final AppContext app;

  @override
  State<CardPage> createState() => _CardPageState();
}

class _CardPageState extends State<CardPage> {
  Loadable<CardAccount> _account = const Loading();
  Loadable<DormPower> _power = const Loading();
  Loadable<List<Trade>> _trades = const Loading();

  final _rail = PageController(viewportFraction: 0.8);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _rail.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _account = const Loading();
      _power = const Loading();
      _trades = const Loading();
    });
    final now = DateTime.now();
    await Future.wait([
      loadInto(widget.app.smartcard.account).then((v) {
        if (mounted) setState(() => _account = v);
      }),
      loadInto(() => loadDormPower(widget.app)).then((v) {
        if (mounted) setState(() => _power = v);
      }),
      loadInto(() => widget.app.smartcard
          .trades(from: DateTime(now.year, now.month), to: now)).then((v) {
        if (mounted) setState(() => _trades = v);
      }),
    ]);
  }

  Future<void> _push(Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    // 换了宿舍、申请了用水码之类，回来时这一页要跟上。
    if (mounted) await _load();
  }

  Future<void> _signIn(NeedsLogin<Object?> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  pageInset + Gap.xs, Gap.xl, pageInset, Gap.xl),
              child: Text(l10n.tabCard, style: t.pageTitle),
            ),
            SizedBox(
              height: 160,
              child: PageView(
                controller: _rail,
                padEnds: false,
                children: [
                  _railItem(0, _BalanceTile(account: _account)),
                  _railItem(
                    1,
                    _PowerTile(
                      power: _power,
                      onTap: () => _push(ElectricityPage(app: widget.app)),
                    ),
                  ),
                ],
              ),
            ),
            _Dots(controller: _rail, count: 2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: RucPillButton(
                label: l10n.cardPayCode,
                icon: Icons.qr_code_2_rounded,
                primary: true,
                onPressed: () => PayCodePage.open(context, widget.app),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
              child: Row(
                children: [
                  Expanded(
                    child: RoundAction(
                      icon: Icons.water_drop_outlined,
                      label: l10n.cardWaterCode,
                      iconColor: c.water,
                      onTap: () => WaterCodeSheet.open(context, widget.app),
                    ),
                  ),
                  Expanded(
                    child: RoundAction(
                      icon: Icons.bar_chart_rounded,
                      label: l10n.cardBill,
                      onTap: () => _push(BillPage(app: widget.app)),
                    ),
                  ),
                  Expanded(
                    child: RoundAction(
                      icon: Icons.bolt_rounded,
                      label: l10n.cardElectricityTitle,
                      onTap: () => _push(ElectricityPage(app: widget.app)),
                    ),
                  ),
                  Expanded(
                    child: RoundAction(
                      icon: Icons.grid_view_rounded,
                      label: l10n.cardMore,
                      onTap: () => CardMoreSheet.open(context, widget.app),
                    ),
                  ),
                ],
              ),
            ),
            _monthHeader(context, l10n),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: Container(
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(Radii.card),
                ),
                clipBehavior: Clip.antiAlias,
                child: switch (_trades) {
                  Loading() => RucMessage.loading(),
                  NeedsLogin() && final state => RucNeedsLogin(
                      system: state.system, onSignIn: () => _signIn(state)),
                  Failed(error: final error) =>
                    RucFailure(error: error, onRetry: _load),
                  Ready(value: final trades) => Column(
                      children: [
                        if (trades.isEmpty)
                          RucMessage(text: l10n.tradesEmptyMonth)
                        else
                          for (final trade in trades.take(3))
                            TradeRow(trade: trade),
                        Divider(height: 1, color: c.background),
                        InkWell(
                          onTap: () => _push(TradesPage(app: widget.app)),
                          child: SizedBox(
                            height: 50,
                            child: Center(
                              child: Text(l10n.tradesAll,
                                  style: t.cardTitle.copyWith(fontSize: 14.5)),
                            ),
                          ),
                        ),
                      ],
                    ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _railItem(int index, Widget child) => Padding(
        padding: EdgeInsets.only(left: index == 0 ? pageInset : Gap.m - 6, right: 6),
        child: child,
      );

  /// 「11月 ›   −¥65.55」：本月支出合计，点进去看账单。
  ///
  /// 合计由本月流水里的支出相加得来，不另取账单接口——实测两者一致。
  Widget _monthHeader(BuildContext context, L10n l10n) {
    final t = context.type;
    final spent = switch (_trades) {
      Ready(value: final trades) => trades
          .where((trade) => trade.amount < 0)
          .fold<int>(0, (sum, trade) => sum + trade.amount),
      _ => null,
    };
    return InkWell(
      onTap: () => _push(BillPage(app: widget.app)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            pageInset + Gap.xs, Gap.xl, pageInset + Gap.xs, Gap.m),
        child: Row(
          children: [
            Text(l10n.billMonth(DateTime.now()),
                style: t.pageTitle.copyWith(fontSize: 20)),
            const SizedBox(width: 2),
            const Icon(Icons.chevron_right_rounded, size: 22),
            const Spacer(),
            if (spent != null) Text(yuanSign(spent), style: t.figureM),
          ],
        ),
      ),
    );
  }
}

class _BalanceTile extends StatelessWidget {
  const _BalanceTile({required this.account});

  final Loadable<CardAccount> account;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final fg = c.onCardSurface;

    return Container(
      padding: const EdgeInsets.all(Gap.xl + 2),
      decoration: BoxDecoration(
        color: c.cardSurface,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(l10n.cardBalance,
                    style: t.cardTitle.copyWith(color: fg)),
              ),
              // 「正常」不说；挂失、冻结这类才值得占一个角标。
              if (account case Ready(value: final a)
                  when a.statusLabel != '正常')
                Text(a.statusLabel, style: t.cardTitle.copyWith(color: fg)),
            ],
          ),
          switch (account) {
            // 余额四位数以上时 56 号排不下一行，缩小而不是折行。
            Ready(value: final a) => FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(yuanSign(a.balance),
                    maxLines: 1, style: t.figureXL.copyWith(color: fg)),
              ),
            Loading() => Text('—', style: t.figureXL.copyWith(color: fg)),
            _ => Icon(Icons.error_outline_rounded, color: fg, size: 32),
          },
        ],
      ),
    );
  }
}

class _PowerTile extends StatelessWidget {
  const _PowerTile({required this.power, required this.onTap});

  final Loadable<DormPower> power;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Gap.xl + 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Expanded(
                      child: Text(l10n.cardElectricity, style: t.cardTitle)),
                  if (power case Ready(value: DormPower(dorm: final dorm?)))
                    Text(dormLabel(dorm),
                        style: t.rowMeta.copyWith(
                            fontSize: 13.5, color: c.textSecondary)),
                ],
              ),
              switch (power) {
                Ready(value: DormPower(power: final p?)) => FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: FigureWithUnit(
                      figure: kwh(p.kwh),
                      unit: l10n.unitKwh,
                      style: t.figureXL,
                    ),
                  ),
                Ready() => Text(l10n.dormChoose,
                    style: t.cardTitle.copyWith(fontSize: 18)),
                Loading() => Text('—', style: t.figureXL),
                _ => Icon(Icons.error_outline_rounded,
                    color: c.textSecondary, size: 32),
              },
            ],
          ),
        ),
      ),
    );
  }
}

/// 横滑卡片下面的页码点，告诉人右边还有一张。
class _Dots extends StatelessWidget {
  const _Dots({required this.controller, required this.count});

  final PageController controller;
  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gap.m),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final page = controller.hasClients ? (controller.page ?? 0) : 0;
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < count; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: page.round() == i ? 18 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: page.round() == i
                        ? c.textPrimary
                        : c.textTertiary.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
