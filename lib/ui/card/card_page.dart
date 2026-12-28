import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/blocks.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../state/usage_log.dart';
import '../../state/settings.dart' show AuthScope;
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../../net/http_client.dart';
import '../async_view.dart';
import '../auth_prompt.dart';
import '../../auth/topology.dart';
import '../browser/browser.dart';
import 'balance_card.dart';
import 'bill_page.dart';
import 'card_face.dart';
import 'card_format.dart';
import 'card_more_sheet.dart';
import 'card_rail.dart';
import 'electricity_page.dart';
import 'fee_sheets.dart';
import 'pay_code_page.dart';
import 'scan_flow.dart';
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
  const CardPage({super.key, required this.active, this.controller});

  /// 这个标签页当前是否在前台。卡面翻开时，切走就翻回去。
  final bool active;

  /// 外壳给的滚动控制器：再点一次当前标签时由它滚回顶部。
  final ScrollController? controller;

  @override
  ConsumerState<CardPage> createState() => _CardPageState();
}

class _CardPageState extends ConsumerState<CardPage> {
  final _scanKey = GlobalKey();
  final _balanceKey = GlobalKey();

  /// 扫码付款时余额卡被拿起来了。
  final _lifted = ValueNotifier(false);

  @override
  void dispose() {
    _lifted.dispose();
    super.dispose();
  }

  void _scan() => ScanFlow.open(
        context,
        origin: globalRectOf(_scanKey),
        slot: CardSlot(
          measure: () => globalRectOf(_balanceKey),
          lifted: _lifted,
          prepare: () {
            final controller = widget.controller;
            if (controller != null && controller.hasClients) controller.jumpTo(0);
          },
        ),
      );

  Future<void> _refresh() async {
    await forgetDorm(ref);
    if (!mounted) return;
    await Future.wait([
      ref.refresh(cardAccountProvider.future),
      ref.refresh(dormPowerProvider.future),
      ref.refresh(monthTradesProvider((thisMonth(), TradeKind.all)).future),
      ref.refresh(monthlyBillProvider(billMonthKey(thisMonth())).future),
    ]).then((_) {}, onError: (Object _) {
      // 失败由各块自己显示出来；下拉的转圈只需要知道结束了。
    });
  }

  Future<void> _copyError(Object error) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: '$error'));
    messenger.showRucSnackBar(l10n.errorCopied);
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

    // 右上角是校园卡的官方网页：保安若只认网页，从这里一步打开。
    final actions = [
      RucBarAction(
        icon: Icons.open_in_browser_rounded,
        tooltip: l10n.cardWebVersion,
        onPressed: () => openInApp(context, smartcardEntry, l10n.tabCard, refresh: [cardAccountProvider, monthTradesProvider, monthlyBillProvider]),
      ),
    ];

    // 进不了校园卡系统（被拒，或被送到错误页）时，余额、电量、流水三块是同一个原
    // 因失败的：整页只说这一件事，不让三块各报一遍。错误页不说原因，所以只说「没
    // 接受」，不说成「无权使用」。
    if (!account.isLoading) {
      switch (account.error) {
        case final AccessDenied denied:
          return RucPage(
            controller: widget.controller,
            title: l10n.tabCard,
            actions: actions,
            children: [RucDenied(error: denied)],
          );
        case final SmartcardEntryFailed failed:
          return RucPage(
            controller: widget.controller,
            title: l10n.tabCard,
            actions: actions,
            children: [
              RucMessage(
                icon: Icons.error_outline_rounded,
                text: l10n.cardEntryRejected,
                detail: l10n.cardEntryRejectedDetail,
                actionLabel: l10n.actionRetry,
                onAction: _refresh,
                secondaryLabel: l10n.actionCopyError,
                onSecondary: () => _copyError(failed),
              ),
            ],
          );
      }
    }

    return RucPage(
      controller: widget.controller,
      title: l10n.tabCard,
      actions: actions,
      onRefresh: _refresh,
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        CardRail(
          active: widget.active,
          balance: switch (account.value) {
            final value? => PluginWrap(point: cardBalanceBlock, data: value, child: BalanceCard(account: account)),
            null => BalanceCard(account: account),
          },
          power: PluginWrap(
            point: cardPowerBlock,
            data: ref.watch(dormPowerProvider).value ?? const DormPower(null, null),
            child: _PowerTile(
              power: ref.watch(dormPowerProvider),
              onTap: () => _push(AppPages.power(const ElectricityPage())),
            ),
          ),
          // 照片在这里就开始取：等到翻面时再取，第一次出示就要干等。
          face: switch (account.value) {
            final value? => OfficialCardFace(
                account: value, photo: ref.watch(cardPhotoProvider)),
            null => null,
          },
          balanceKey: _balanceKey,
          lifted: _lifted,
          willVerify: () => willAskFor(context, AuthScope.cardFace),
          verify: () => passGuard(context, AuthScope.cardFace),
        ),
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
                  onPressed: () {
                    recordOpen(context, 'payCode');
                    PayCodePage.open(context);
                  },
                ),
              ),
              const SizedBox(width: Gap.m - 2),
              Expanded(
                flex: 2,
                child: RucButton(
                  key: _scanKey,
                  label: l10n.cardScan,
                  icon: Icons.qr_code_scanner_rounded,
                  onPressed: _scan,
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
                  icon: Icons.water_drop_rounded,
                  label: l10n.cardWaterCode,
                  iconColor: c.water,
                  onTap: () {
                    recordOpen(context, 'waterCode');
                    WaterCodeSheet.open(context);
                  },
                ),
              ),
              Expanded(
                child: RoundAction(
                  icon: Icons.bar_chart_rounded,
                  label: l10n.cardBill,
                  onTap: () => _push(AppPages.bill(const BillPage())),
                ),
              ),
              Expanded(
                child: RoundAction(
                  icon: Icons.add_card_rounded,
                  label: l10n.tradeKindTopUp,
                  onTap: () => TopUpSheet.open(context),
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
        _monthHeader(context, l10n, ref.watch(monthlyBillProvider(billMonthKey(thisMonth())))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Material(
            color: c.surface,
            shape: rucShape(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: RucAsync(
              resize: true,
              value: trades,
              onRetry: () => ref.invalidate(monthTradesProvider(tradesKey)),
              data: (trades) => Column(
                  children: [
                    if (trades.isEmpty)
                      RucMessage(text: l10n.tradesEmptyMonth)
                    else
                      // 刚付的一笔从最上面展开，其余的往下让。
                      RucColumnChanges(children: _latest(trades)),
                    const Divider(),
                    InkWell(
                      onTap: () => _push(AppPages.trades(const TradesPage())),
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
    );
  }

  /// 最近三笔。流水没有编号，按时刻、终端、商户、金额认；完全一样的几笔再按次序分开。
  static List<Widget> _latest(List<Trade> trades) {
    final seen = <Object, int>{};
    return [
      for (final trade in trades.take(3))
        TradeRow(
          key: ValueKey(switch ((trade.at, trade.terminal, trade.merchant, trade.amount)) {
            final id => (id, seen.update(id, (n) => n + 1, ifAbsent: () => 0)),
          }),
          trade: trade,
        ),
    ];
  }

  /// 「11月 ›   −¥65.55」：本月支出合计，点进去看账单。
  ///
  /// 合计取自账单，与点进去看到的是同一个数，见 [monthlyBillProvider]。
  Widget _monthHeader(
      BuildContext context, L10n l10n, AsyncValue<MonthlyBill> bill) {
    final t = context.type;
    final spent = bill.value?.total;
    return InkWell(
      onTap: () => _push(AppPages.bill(const BillPage())),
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
            RucSwitcher(
              alignment: Alignment.centerRight,
              child: spent == null
                  ? const SizedBox.shrink()
                  : RucNumberText(yuanSign(-spent), value: spent, style: t.figureM),
            ),
          ],
        ),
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
                  Text(l10n.cardElectricity, maxLines: 1, style: t.label),
                  const SizedBox(width: Gap.s),
                  Expanded(child: RucSwitcher(
                    alignment: Alignment.centerRight,
                    child: switch (power.value) {
                      DormPower(dorm: final dorm?) =>
                        Text(
                          dormLabel(dorm),
                          key: ValueKey(dormLabel(dorm)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: t.rowMeta,
                        ),
                      _ => const SizedBox.shrink(),
                    },
                  )),
                ],
              ),
              // 字号放大时下面这一块让着上面那行，缩小，不溢出。
              Flexible(
                child: RucSwitcher(
                  alignment: Alignment.bottomLeft,
                  child: switch (power) {
                    AsyncValue(error: SessionExpired(), isLoading: false) =>
                      Text(l10n.cardSignInToSee, key: const ValueKey(#signIn), style: t.heading),
                    AsyncValue(hasError: true, isLoading: false) => Icon(
                        Icons.error_outline_rounded,
                        key: const ValueKey(#error),
                        color: c.textSecondary,
                        size: 32),
                    AsyncValue(value: DormPower(power: final p?)) => FittedBox(
                        key: const ValueKey(#value),
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: FigureWithUnit(
                          figure: kwh(p.kwh),
                          unit: l10n.unitKwh,
                          style: t.figureXL,
                        ),
                      ),
                    AsyncValue(hasValue: true) =>
                      Text(l10n.dormChoose, key: const ValueKey(#choose), style: t.heading),
                    _ => Text('—', key: const ValueKey(#loading), style: t.figureXL),
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

