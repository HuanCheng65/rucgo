import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../app_context.dart';
import 'notice_card.dart';
import 'schedule_card.dart';

/// 「今天」页。
///
/// 收的是**有时间属性**的事：今天的课、快到期的待办、今天的预约、要截止的活动、
/// 新到的通知。没有时间属性的入口一律在「服务」页，不在这里。
///
/// 每张卡片自己取数、自己失败、自己重试。整页共用一次加载会让任意一个系统的故障
/// 拖垮其他卡片，而学校这几个系统的可用性彼此独立。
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
          ScheduleCard(app: app),
          const SizedBox(height: Gap.l),
          NoticeCard(app: app),
        ],
      ),
    );
  }
}
