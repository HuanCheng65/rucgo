import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/smartcard.dart';
import '../card/card_format.dart';
import '../card/electricity_page.dart';
import '../../net/http_client.dart';
import '../async_view.dart';
import '../me/me_page.dart';
import 'notice_card.dart';
import 'reservations_card.dart';
import 'schedule_card.dart';

/// 「今天」页。
///
/// 收的是**有时间属性**的事：今天的课、快到期的待办、今天的预约、要截止的活动、
/// 新到的通知。没有时间属性的入口一律在「服务」页，不在这里。
///
/// 校园卡余额与宿舍电量是例外，各占半行：它们是出门前要扫一眼的状态（钱够不够、
/// 电还剩多少），不是入口。点余额去校园卡标签，点电量去电费页。
///
/// 每张卡片自己取数、自己失败、自己重试。整页共用一次加载会让任意一个系统的故障
/// 拖垮其他卡片，而学校这几个系统的可用性彼此独立。
class TodayPage extends StatelessWidget {
  const TodayPage({super.key, required this.onOpenCard});

  /// 切到「校园卡」标签。
  final VoidCallback onOpenCard;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final now = DateTime.now();
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, Gap.xs, Gap.xl),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(l10n.todayDate(now), style: t.pageTitle),
                      const SizedBox(width: Gap.m - 2),
                      Text(l10n.todayWeekday(now), style: t.label),
                    ],
                  ),
                ),
                // 「我」：身份、登录状态、退出。原型里一开始就在这个位置。
                Tooltip(
                  message: l10n.meEntry,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const MePage())),
                    child: const ProfileAvatar(),
                  ),
                ),
              ],
            ),
          ),
          const ScheduleCard(),
          // 有要去的预约才出现，自己带着上边距。
          const ReservationsCard(),
          const SizedBox(height: Gap.m - 2),
          _CardTiles(onOpenCard: onOpenCard),
          const SizedBox(height: Gap.m - 2),
          const NoticeCard(),
        ],
      ),
    );
  }
}

/// 余额与电量。与校园卡页看的是同一份数据，见 [cardAccountProvider]。
///
/// 这两块是概览，失败了只显示「—」，不在「今天」页上摆错误提示和登录按钮：
/// 校园卡页里有完整的那一份，点进去就看得到原因。
class _CardTiles extends ConsumerWidget {
  const _CardTiles({required this.onOpenCard});

  final VoidCallback onOpenCard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(cardAccountProvider);
    final power = ref.watch(dormPowerProvider);
    // 当前身份用不了校园卡：两块都不出现，原因在校园卡页里。
    if (account.error is AccessDenied && !account.isLoading) {
      return const SizedBox.shrink();
    }

    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    Widget tile({
      required Color bg,
      required Color fg,
      required String title,
      required Widget figure,
      required VoidCallback onTap,
    }) =>
        Expanded(
          child: Material(
            color: bg,
            borderRadius: BorderRadius.circular(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                height: 132,
                child: Padding(
                  padding: const EdgeInsets.all(Gap.l + 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(title, style: t.label.copyWith(color: fg)),
                      FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: figure),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

    final balance = account.showsValue
        ? yuanSign(account.requireValue.balance)
        : '—';

    return Row(
      children: [
        tile(
          bg: c.cardSurface,
          fg: c.onCardSurface,
          title: l10n.cardBalance,
          figure: Text(balance,
              style: t.figureL.copyWith(color: c.onCardSurface)),
          onTap: onOpenCard,
        ),
        const SizedBox(width: Gap.m - 2),
        tile(
          bg: c.surface,
          fg: c.textPrimary,
          title: l10n.cardElectricity,
          figure: switch (power) {
            _ when !power.showsValue => Text('—', style: t.figureL),
            AsyncValue(value: DormPower(power: final p?)) =>
              FigureWithUnit(figure: kwh(p.kwh), unit: l10n.unitKwh, style: t.figureL),
            _ => Text(l10n.dormChoose, style: t.heading),
          },
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const ElectricityPage())),
        ),
      ],
    );
  }
}
