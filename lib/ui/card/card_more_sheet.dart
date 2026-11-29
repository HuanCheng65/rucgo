import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../browser/browser.dart';
import 'bill_page.dart';
import 'card_format.dart';
import 'card_manage_sheets.dart';
import 'electricity_page.dart';
import 'fee_sheets.dart';
import 'pay_code_page.dart';
import 'scan_flow.dart';
import 'trades_page.dart';
import 'water_code_sheet.dart';

/// 校园卡的全部功能，分组摆开，每个都有名字。
///
/// 网页上还有、这里没做的（如个人设置里的换卡样），收在「网页版」里。
class CardMoreSheet extends StatelessWidget {
  const CardMoreSheet({super.key});

  static Future<void> open(BuildContext context) =>
      showRucSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: context.colors.surface,
        builder: (_) => const CardMoreSheet(),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final navigator = Navigator.of(context);

    // 先关掉面板再去目标页，返回时回到校园卡页，而不是回到面板。
    void go(Future<void> Function(BuildContext) open) {
      final host = navigator.context;
      navigator.pop();
      open(host);
    }

    void push(Widget page) => go((host) =>
        Navigator.of(host).push(MaterialPageRoute<void>(builder: (_) => page)));

    Widget group(String title, List<Widget> actions) => Padding(
          padding: const EdgeInsets.only(bottom: Gap.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.m),
                child: Text(title, style: t.label),
              ),
              GridView.count(
                crossAxisCount: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                childAspectRatio: 0.95,
                children: actions,
              ),
            ],
          ),
        );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
        child: RoundActionBackground(
          // 圆形按钮在这里压在白底上，换成页面底色才看得出是个按钮。
          color: c.surfaceMuted,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: Gap.xl),
                child: Text(l10n.cardMoreTitle,
                    style: t.heading),
              ),
              group(l10n.cardGroupCounter, [
                RoundAction(
                  icon: Icons.qr_code_2_rounded,
                  label: l10n.cardPayCode,
                  filled: true,
                  onTap: () => go((host) => PayCodePage.open(host)),
                ),
                RoundAction(
                  icon: Icons.qr_code_scanner_rounded,
                  label: l10n.cardScan,
                  onTap: () => go((host) => ScanFlow.open(host)),
                ),
                RoundAction(
                  icon: Icons.water_drop_outlined,
                  label: l10n.cardWaterCode,
                  iconColor: c.water,
                  onTap: () => go((host) => WaterCodeSheet.open(host)),
                ),
                RoundAction(
                  icon: Icons.add_card_rounded,
                  label: l10n.tradeKindTopUp,
                  onTap: () => go((host) => TopUpSheet.open(host)),
                ),
              ]),
              group(l10n.cardGroupRecords, [
                RoundAction(
                  icon: Icons.bar_chart_rounded,
                  label: l10n.cardBill,
                  onTap: () => push(const BillPage()),
                ),
                RoundAction(
                  icon: Icons.receipt_long_outlined,
                  label: l10n.tradesTitle,
                  onTap: () => push(const TradesPage()),
                ),
              ]),
              group(l10n.cardGroupDorm, [
                RoundAction(
                  icon: Icons.bolt_rounded,
                  label: l10n.cardElectricityTitle,
                  onTap: () => push(const ElectricityPage()),
                ),
                RoundAction(
                  icon: Icons.home_outlined,
                  label: l10n.dormTitle,
                  onTap: () => push(const DormPickerPage()),
                ),
                RoundAction(
                  icon: Icons.wifi_rounded,
                  label: l10n.netFee,
                  onTap: () => go((host) => NetFeeSheet.open(host)),
                ),
              ]),
              group(l10n.cardGroupOther, [
                RoundAction(
                  icon: Icons.credit_card_off_outlined,
                  label: l10n.cardLoss,
                  onTap: () => go((host) => CardLossSheet.open(host)),
                ),
                RoundAction(
                  icon: Icons.password_rounded,
                  label: l10n.cardPasswordTitle,
                  onTap: () => go((host) => CardPasswordSheet.open(host)),
                ),
                RoundAction(
                  icon: Icons.tune_rounded,
                  label: l10n.cardQuotaTitle,
                  onTap: () => go((host) => CardQuotaSheet.open(host)),
                ),
                RoundAction(
                  icon: Icons.open_in_browser_rounded,
                  label: l10n.cardWebVersion,
                  onTap: () => go((host) =>
                      openInApp(host, smartcardEntry, l10n.tabCard)),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
