import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../me/me_page.dart';
import 'tiles/tile_board.dart';
import 'tiles/tile_specs.dart';

/// 「今天」页。
///
/// 收的是**有时间属性**的事：今天的课、快到期的待办、今天的预约、要截止的活动、
/// 新到的通知。没有时间属性的入口一律在「服务」页，不在这里。
///
/// 校园卡余额与宿舍电量是例外：它们是出门前要扫一眼的状态（钱够不够、电还剩
/// 多少），不是入口。
///
/// 页面本身是一张磁贴网格（[TileBoard]），放哪些、放多大由人自己定，默认的布局
/// 见 [defaultTodayTiles]。每块磁贴自己取数、自己失败、自己重试：整页共用一次加载
/// 会让任意一个系统的故障拖垮其他磁贴，而学校这几个系统的可用性彼此独立。
class TodayPage extends StatelessWidget {
  const TodayPage({super.key, required this.nav});

  /// 切到「课表」「校园卡」标签。
  final TodayNav nav;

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
          TileBoard(nav: nav),
        ],
      ),
    );
  }
}
