import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../app_context.dart';
import 'notice_card.dart';

/// 「今天」页。
///
/// 收的是**有时间属性**的事：今天的课、快到期的待办、今天的预约、要截止的活动、
/// 新到的通知。没有时间属性的入口一律在「服务」页，不在这里。
///
/// 目前只有通知公告一张卡片——它的数据源是四个系统里唯一已经完整验证过的。其余
/// 卡片按同一形状逐张接上：每张卡片自己取数、自己失败、自己重试。
class TodayPage extends StatelessWidget {
  const TodayPage({super.key, required this.app});

  final AppContext app;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, 0, Gap.l),
            child: Text(l10n.tabToday, style: context.type.pageTitle),
          ),
          NoticeCard(app: app),
        ],
      ),
    );
  }
}
