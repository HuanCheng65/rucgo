import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/hall/guide.dart';
import '../../systems/hall/hall.dart';
import '../failure.dart';
import '../web_page.dart';
import 'guide_view.dart';
import 'hall_apply_page.dart';
import 'hall_topic_page.dart';
import 'reserve_pages.dart';

/// 一个事项：主管部门、办事指南、办理入口。
///
/// 办理目前打开网页的发起页；表单原生化之后换成原生表单，这一页的结构不变。
class HallMatterPage extends StatelessWidget {
  const HallMatterPage({super.key, required this.matter});

  final HallMatter matter;

  static final _base = Uri.parse('https://service.ruc.edu.cn/');

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final matter = this.matter;
    final entry = matter.entry;
    final pcOnly = matter is HallFormMatter && matter.pcOnly;
    final campusOnly = matter is HallLinkMatter && matter.campusOnly;

    // 解析失败只影响指南这一块：入口照样能用，指南处说清楚出了什么错。
    Widget guide;
    if (matter.guide.trim().isEmpty) {
      guide = RucMessage(text: l10n.hallNoGuide);
    } else {
      try {
        guide = GuideView(blocks: parseGuide(matter.guide, base: _base));
      } on FormatException catch (error) {
        guide = RucFailure(error: error, onRetry: null);
      }
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: Gap.xl),
                children: [
                  HallTitle(text: matter.name),
                  if (matter.departments.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.l),
                      child: Text(matter.departments.join('、'), style: t.rowMeta),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, Gap.s),
                    child: Text(l10n.hallGuide, style: t.label),
                  ),
                  guide,
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
              child: switch ((entry, pcOnly)) {
                (_, true) => Text(l10n.hallPcOnly,
                    style: t.rowMeta.copyWith(color: c.textSecondary), textAlign: TextAlign.center),
                (null, _) => Text(l10n.hallNoEntry,
                    style: t.rowMeta.copyWith(color: c.textSecondary), textAlign: TextAlign.center),
                (final Uri url, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (campusOnly)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Gap.s),
                          child: Text(l10n.hallCampusOnly,
                              style: t.rowMeta.copyWith(color: c.textSecondary), textAlign: TextAlign.center),
                        ),
                      // 表单事项与预约在应用内办；外链仍是网页。
                      if (matter is HallFormMatter)
                        RucButton(
                          label: l10n.hallApply,
                          primary: true,
                          onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(builder: (_) => HallApplyPage(matter: matter))),
                        )
                      else if (matter is HallReserveMatter)
                        RucButton(
                          label: l10n.hallApply,
                          primary: true,
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            // 网页的跳转规则：1 是预约大厅，其余直接是一处资源。
                            builder: (_) => matter.sourceType == 1
                                ? ReserveHallPage(hallId: matter.id, title: matter.name)
                                : ReserveResourcePage(resourceId: matter.id, title: matter.name),
                          )),
                        )
                      else if (matter case HallLinkMatter(reserveHallId: final int hallId))
                        RucButton(
                          label: l10n.hallApply,
                          primary: true,
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => ReserveHallPage(hallId: hallId, title: matter.name),
                          )),
                        )
                      else
                        RucButton(
                          label: l10n.hallApply,
                          icon: Icons.north_east_rounded,
                          primary: true,
                          onPressed: () => openInApp(context, url, matter.name),
                        ),
                    ],
                  ),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 打开一项事项。指向专题的链接事项直接打开专题页：专题本身就是一组事项的入口，
/// 没有自己的指南，与网页点了直接进专题一样；其余先到事项页看指南。
void openHallMatter(BuildContext context, HallMatter matter) {
  final page = switch (matter) {
    HallLinkMatter(topicId: final int id) => HallTopicPage(topicId: id, title: matter.name),
    _ => HallMatterPage(matter: matter),
  };
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
}

/// 一组事项，一项一行，下面注主管部门。
class HallMatterGroup extends StatelessWidget {
  const HallMatterGroup({super.key, required this.matters});

  final List<HallMatter> matters;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, matter) in matters.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == matters.length - 1,
            child: RucListRow(
              title: matter.name,
              meta: matter.departments.isEmpty ? null : matter.departments.join('、'),
              onTap: () => openHallMatter(context, matter),
            ),
          ),
      ],
    );
  }
}

/// 事项与申请页的页头：返回按钮，下面是名字。
///
/// 不用 [RucPageHeader] 的页面大标题：事项与申请的名字动辄二三十个字（「“一站式”
/// 学生社区空间预约申请表-大型研讨室（中关村校区）（审批制）」），用页面标题的
/// 字号要占三四行。
class HallTitle extends StatelessWidget {
  const HallTitle({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, 0, 0),
            child: BackButton(color: context.colors.textPrimary),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xs, pageInset, Gap.l),
            child: Text(text, style: context.type.heading),
          ),
        ],
      );
}
