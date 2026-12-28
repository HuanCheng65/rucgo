import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart' show SessionExpired;
import '../../systems/smartcard/smartcard.dart';
import 'card_format.dart';

/// 校园卡页横滑第一张：余额。扫码付款时被拿起来的也是它。
class BalanceCard extends StatelessWidget {
  const BalanceCard({super.key, required this.account, this.shownBalance});

  final AsyncValue<CardAccount> account;

  /// 显示这个数而不是账户里的余额。扫码付款时卡被拿起来，付完这个数一换，余额就在卡上
  /// 滚到新值。
  final int? shownBalance;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final fg = c.onCardSurface;

    return Container(
      padding: const EdgeInsets.all(Gap.xl + 2),
      decoration: ShapeDecoration(color: c.cardSurface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              // 「正常」不说；挂失、冻结这类跟在「余额」后面。
              Expanded(
                child: Text(switch (account.value) {
                  final a? when a.statusLabel != '正常' => l10n.cardBalanceWithStatus(a.statusLabel),
                  _ => l10n.cardBalance,
                }, style: t.label.copyWith(color: fg)),
              ),
              // 告诉人这张能翻：没有这个记号，几乎没人会去点余额。
              // 一直占着位置，只改透明度：余额取到时「余额」两个字不被顶一下。
              AnimatedOpacity(
                opacity: account.hasValue ? 1 : 0,
                duration: Motion.enter,
                curve: Motion.enterCurve,
                child: FlipHint(color: fg),
              ),
            ],
          ),
          // 字号放大时下面这一块让着上面那行，缩小，不溢出。
          Flexible(
            child: RucSwitcher(
              alignment: Alignment.bottomLeft,
              child: switch (account) {
                // 没登录不是故障，不画错误图标。登录在下面流水那一块里。
                AsyncValue(error: SessionExpired(), isLoading: false) => Text(
                  l10n.cardSignInToSee,
                  key: const ValueKey(#signIn),
                  style: t.heading.copyWith(color: fg),
                ),
                AsyncValue(hasError: true, isLoading: false) => Icon(
                  Icons.error_outline_rounded,
                  key: const ValueKey(#error),
                  color: fg,
                  size: 32,
                ),
                // 余额四位数以上时 56 号排不下一行，缩小而不是折行。
                AsyncValue(:final value?) => FittedBox(
                  key: const ValueKey(#value),
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: RucNumberText(
                    yuanSign(shownBalance ?? value.balance),
                    value: shownBalance ?? value.balance,
                    style: t.figureXL.copyWith(color: fg),
                  ),
                ),
                _ => Text('—', key: const ValueKey(#loading), style: t.figureXL.copyWith(color: fg)),
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 余额卡右上角的「卡面」记号。
class FlipHint extends StatelessWidget {
  const FlipHint({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(Gap.s, 4, Gap.m - 2, 4),
      decoration: ShapeDecoration(color: color.withValues(alpha: 0.16), shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.badge_rounded, size: 16, color: color),
          const SizedBox(width: 5),
          Text(l10n.cardFaceShow, style: context.type.badge.copyWith(color: color)),
        ],
      ),
    );
  }
}
