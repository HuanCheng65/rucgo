import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../../net/http_client.dart';
import '../async_view.dart';
import 'bill_page.dart';
import 'card_format.dart';
import 'card_more_sheet.dart';
import 'electricity_page.dart';
import 'pay_code_page.dart';
import 'scan_page.dart';
import 'trades_page.dart';
import 'water_code_sheet.dart';

/// 「校园卡」标签页。
///
/// 主次按使用频率排：余额与宿舍电量（可横滑的两张）→ 付款码 → 用水码、账单、电费
/// 与全部 → 本月流水。挂失、限额这类低频的收在「全部」里，不占版面。
///
/// 三块各取各的：余额、电量、流水分属不同接口，一块失败不该拖着另外两块。数据在
/// [cardAccountProvider] 等处，与「今天」页共用；进出二级页不重取。
class CardPage extends ConsumerStatefulWidget {
  const CardPage({super.key});

  @override
  ConsumerState<CardPage> createState() => _CardPageState();
}

class _CardPageState extends ConsumerState<CardPage> {
  final _rail = PageController(viewportFraction: 0.8);

  @override
  void dispose() {
    _rail.dispose();
    super.dispose();
  }

  Future<void> _refresh() => Future.wait([
        ref.refresh(cardAccountProvider.future),
        ref.refresh(dormPowerProvider.future),
        ref.refresh(monthTradesProvider((thisMonth(), TradeKind.all)).future),
      ]).then((_) {}, onError: (Object _) {
        // 失败由各块自己显示出来；下拉的转圈只需要知道结束了。
      });

  Future<void> _copyError(Object error) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: '$error'));
    messenger.showSnackBar(SnackBar(content: Text(l10n.errorCopied)));
  }

  void _push(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final account = ref.watch(cardAccountProvider);
    final tradesKey = (thisMonth(), TradeKind.all);
    final trades = ref.watch(monthTradesProvider(tradesKey));

    final title = Padding(
      padding: const EdgeInsets.fromLTRB(
          pageInset + Gap.xs, Gap.xl, pageInset, Gap.xl),
      child: Text(l10n.tabCard, style: t.pageTitle),
    );

    // 进不了校园卡系统（被拒，或被送到错误页）时，余额、电量、流水三块是同一个原
    // 因失败的：整页只说这一件事，不让三块各报一遍。错误页不说原因，所以只说「没
    // 接受」，不说成「无权使用」。
    if (!account.isLoading) {
      switch (account.error) {
        case final AccessDenied denied:
          return SafeArea(
            child: ListView(children: [title, RucDenied(error: denied)]),
          );
        case final SmartcardEntryFailed failed:
          return SafeArea(
            child: ListView(children: [
              title,
              RucMessage(
                icon: Icons.error_outline_rounded,
                text: l10n.cardEntryRejected,
                detail: l10n.cardEntryRejectedDetail,
                actionLabel: l10n.actionRetry,
                onAction: _refresh,
                secondaryLabel: l10n.actionCopyError,
                onSecondary: () => _copyError(failed),
              ),
            ]),
          );
      }
    }

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            title,
            SizedBox(
              height: 160,
              child: PageView(
                controller: _rail,
                padEnds: false,
                children: [
                  _railItem(0, _BalanceTile(account: account)),
                  _railItem(
                    1,
                    _PowerTile(
                      power: ref.watch(dormPowerProvider),
                      onTap: () => _push(const ElectricityPage()),
                    ),
                  ),
                ],
              ),
            ),
            _Dots(controller: _rail, count: 2),
            // 付款码与扫一扫是同一件事的两个方向（别人扫我、我扫别人），并排，
            // 都带字。付款码用得多，实心、占得宽一些；扫一扫白底，但同样是一个
            // 完整的按钮——收成一个小图标钮，它就成了附属品，找的人得先认图标。
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: RucButton(
                      label: l10n.cardPayCode,
                      icon: Icons.qr_code_2_rounded,
                      primary: true,
                      onPressed: () => PayCodePage.open(context),
                    ),
                  ),
                  const SizedBox(width: Gap.m - 2),
                  Expanded(
                    flex: 2,
                    child: RucButton(
                      label: l10n.cardScan,
                      icon: Icons.qr_code_scanner_rounded,
                      onPressed: () => ScanPage.open(context),
                    ),
                  ),
                ],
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
                      onTap: () => WaterCodeSheet.open(context),
                    ),
                  ),
                  Expanded(
                    child: RoundAction(
                      icon: Icons.bar_chart_rounded,
                      label: l10n.cardBill,
                      onTap: () => _push(const BillPage()),
                    ),
                  ),
                  Expanded(
                    child: RoundAction(
                      icon: Icons.bolt_rounded,
                      label: l10n.cardElectricityTitle,
                      onTap: () => _push(const ElectricityPage()),
                    ),
                  ),
                  Expanded(
                    child: RoundAction(
                      icon: Icons.grid_view_rounded,
                      label: l10n.cardMore,
                      onTap: () => CardMoreSheet.open(context),
                    ),
                  ),
                ],
              ),
            ),
            _monthHeader(context, l10n, trades),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: Container(
                decoration: ShapeDecoration(
                  color: c.surface,
                  shape: rucShape(Radii.card),
                ),
                clipBehavior: Clip.antiAlias,
                child: RucAsync(
                  value: trades,
                  onRetry: () => ref.invalidate(monthTradesProvider(tradesKey)),
                  data: (trades) => Column(
                      children: [
                        if (trades.isEmpty)
                          RucMessage(text: l10n.tradesEmptyMonth)
                        else
                          for (final trade in trades.take(3))
                            TradeRow(trade: trade),
                        Divider(height: 1, color: c.background),
                        InkWell(
                          onTap: () => _push(const TradesPage()),
                          child: SizedBox(
                            height: 50,
                            child: Center(
                              child: Text(l10n.tradesAll,
                                  style: t.button),
                            ),
                          ),
                        ),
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

  Widget _railItem(int index, Widget child) => Padding(
        padding: EdgeInsets.only(left: index == 0 ? pageInset : Gap.m - 6, right: 6),
        child: child,
      );

  /// 「11月 ›   −¥65.55」：本月支出合计，点进去看账单。
  ///
  /// 合计由本月流水里的支出相加得来，不另取账单接口——实测两者一致。
  Widget _monthHeader(
      BuildContext context, L10n l10n, AsyncValue<List<Trade>> trades) {
    final t = context.type;
    final spent = trades.value
        ?.where((trade) => trade.amount < 0)
        .fold<int>(0, (sum, trade) => sum + trade.amount);
    return InkWell(
      onTap: () => _push(const BillPage()),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            pageInset + Gap.xs, Gap.xl, pageInset + Gap.xs, Gap.m),
        child: Row(
          children: [
            Text(l10n.billMonth(DateTime.now()),
                style: t.heading),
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

  final AsyncValue<CardAccount> account;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final fg = c.onCardSurface;

    return Container(
      padding: const EdgeInsets.all(Gap.xl + 2),
      decoration: ShapeDecoration(
        color: c.cardSurface,
        shape: rucShape(Radii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(l10n.cardBalance,
                    style: t.label.copyWith(color: fg)),
              ),
              // 「正常」不说；挂失、冻结这类才值得占一个角标。
              if (account.value case final a? when a.statusLabel != '正常')
                Text(a.statusLabel, style: t.label.copyWith(color: fg)),
            ],
          ),
          switch (account) {
            AsyncValue(hasError: true, isLoading: false) =>
              Icon(Icons.error_outline_rounded, color: fg, size: 32),
            // 余额四位数以上时 56 号排不下一行，缩小而不是折行。
            AsyncValue(:final value?) => FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(yuanSign(value.balance),
                    maxLines: 1, style: t.figureXL.copyWith(color: fg)),
              ),
            _ => Text('—', style: t.figureXL.copyWith(color: fg)),
          },
        ],
      ),
    );
  }
}

class _PowerTile extends StatelessWidget {
  const _PowerTile({required this.power, required this.onTap});

  final AsyncValue<DormPower> power;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    return Material(
      color: c.surface,
      shape: rucShape(Radii.card),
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
                      child: Text(l10n.cardElectricity, style: t.label)),
                  if (power.value case DormPower(dorm: final dorm?))
                    Text(dormLabel(dorm),
                        style: t.rowMeta),
                ],
              ),
              switch (power) {
                AsyncValue(hasError: true, isLoading: false) => Icon(
                    Icons.error_outline_rounded,
                    color: c.textSecondary,
                    size: 32),
                AsyncValue(value: DormPower(power: final p?)) => FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: FigureWithUnit(
                      figure: kwh(p.kwh),
                      unit: l10n.unitKwh,
                      style: t.figureXL,
                    ),
                  ),
                AsyncValue(hasValue: true) =>
                  Text(l10n.dormChoose, style: t.heading),
                _ => Text('—', style: t.figureXL),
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
