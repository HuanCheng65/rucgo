import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../web_page.dart';
import 'bill_page.dart';
import 'card_format.dart';
import 'electricity_page.dart';
import 'fee_sheets.dart';
import 'pay_code_page.dart';
import 'scan_page.dart';
import 'trades_page.dart';
import 'water_code_sheet.dart';

/// 校园卡的全部功能，分组摆开，每个都有名字。
///
/// 挂失、限额、改密码这几样还没做成原生，收在「网页版」里——它们打开的都是
/// 同一个校园卡网页，各列一个入口会让人以为点进去能直达。
class CardMoreSheet extends StatelessWidget {
  const CardMoreSheet({super.key});

  static Future<void> open(BuildContext context) =>
      showModalBottomSheet<void>(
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
                  onTap: () => go((host) => ScanPage.open(host)),
                ),
                RoundAction(
                  icon: Icons.water_drop_outlined,
                  label: l10n.cardWaterCode,
                  iconColor: c.water,
                  onTap: () => go((host) => WaterCodeSheet.open(host)),
                ),
                // 充值只能在微信小程序里办，App 拉不起小程序，这里只说去哪儿办。
                RoundAction(
                  icon: Icons.add_card_rounded,
                  label: l10n.tradeKindTopUp,
                  onTap: () => go(_topUpGuide),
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

Future<void> _topUpGuide(BuildContext context) {
  final l10n = L10n.of(context);
  return showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: dialog.colors.surface,
      title: Text(l10n.tradeKindTopUp, style: dialog.type.heading),
      content: Text(l10n.cardTopUpGuide, style: dialog.type.body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: Text(l10n.actionGotIt),
        ),
      ],
    ),
  );
}
