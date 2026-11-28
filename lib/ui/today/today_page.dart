import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../card/card_format.dart';
import '../card/electricity_page.dart';
import 'notice_card.dart';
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
  const TodayPage({super.key, required this.app, required this.onOpenCard});

  final AppContext app;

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
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(child: Text(l10n.todayDate(now), style: t.pageTitle)),
                Text(l10n.todayWeekday(now), style: t.cardTitle),
              ],
            ),
          ),
          ScheduleCard(app: app),
          const SizedBox(height: Gap.m - 2),
          _CardTiles(app: app, onOpenCard: onOpenCard),
          const SizedBox(height: Gap.m - 2),
          NoticeCard(app: app),
        ],
      ),
    );
  }
}

class _CardTiles extends StatefulWidget {
  const _CardTiles({required this.app, required this.onOpenCard});

  final AppContext app;
  final VoidCallback onOpenCard;

  @override
  State<_CardTiles> createState() => _CardTilesState();
}

class _CardTilesState extends State<_CardTiles> {
  Loadable<CardAccount> _account = const Loading();
  Loadable<DormPower> _power = const Loading();

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 这两块是概览，失败了只显示「—」，不在「今天」页上摆错误提示和登录按钮：
  /// 校园卡页里有完整的那一份，点进去就看得到原因。
  Future<void> _load() async {
    final account = loadInto(widget.app.smartcard.account);
    final power = loadInto(() => loadDormPower(widget.app));
    final a = await account;
    if (mounted) setState(() => _account = a);
    final p = await power;
    if (mounted) setState(() => _power = p);
  }

  Future<void> _openPower() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ElectricityPage(app: widget.app)));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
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
                      Text(title, style: t.cardTitle.copyWith(color: fg)),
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

    final balance = switch (_account) {
      Ready(value: final a) => yuanSign(a.balance),
      _ => '—',
    };

    return Row(
      children: [
        tile(
          bg: c.cardSurface,
          fg: c.onCardSurface,
          title: l10n.cardBalance,
          figure: Text(balance,
              style: t.figureL.copyWith(color: c.onCardSurface)),
          onTap: widget.onOpenCard,
        ),
        const SizedBox(width: Gap.m - 2),
        tile(
          bg: c.surface,
          fg: c.textPrimary,
          title: l10n.cardElectricity,
          figure: switch (_power) {
            Ready(value: DormPower(power: final p?)) =>
              FigureWithUnit(figure: kwh(p.kwh), unit: l10n.unitKwh, style: t.figureL),
            Ready() => Text(l10n.dormChoose, style: t.cardTitle.copyWith(fontSize: 17)),
            _ => Text('—', style: t.figureL),
          },
          onTap: _openPower,
        ),
      ],
    );
  }
}
