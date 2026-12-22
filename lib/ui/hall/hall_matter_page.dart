import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../systems/hall/guide.dart';
import '../../systems/hall/hall.dart';
import '../../state/hall.dart';
import '../failure.dart';
import '../browser/browser.dart';
import 'guide_view.dart';
import 'hall_apply_page.dart';
import 'hall_topic_page.dart';
import 'matter_icons.dart';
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
      body: RucPage(
        title: matter.name,
        longTitle: true,
        padding: const EdgeInsets.only(bottom: Gap.xl),
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: switch ((entry, pcOnly)) {
            (_, true) => Text(
              l10n.hallPcOnly,
              style: t.rowMeta.copyWith(color: c.textSecondary),
              textAlign: TextAlign.center,
            ),
            (null, _) => Text(
              l10n.hallNoEntry,
              style: t.rowMeta.copyWith(color: c.textSecondary),
              textAlign: TextAlign.center,
            ),
            (final Uri url, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (campusOnly)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Gap.s),
                    child: Text(
                      l10n.hallCampusOnly,
                      style: t.rowMeta.copyWith(color: c.textSecondary),
                      textAlign: TextAlign.center,
                    ),
                  ),
                // 表单事项与预约在应用内办；外链仍是网页。
                if (matter is HallFormMatter)
                  RucButton(
                    label: l10n.hallApply,
                    primary: true,
                    onPressed: () =>
                        Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => AppPages.hallApply.of(HallApplyPage(matter: matter), data: matter.id))),
                  )
                else if (matter is HallReserveMatter)
                  RucButton(
                    label: l10n.hallApply,
                    primary: true,
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        // 网页的跳转规则：1 是预约大厅，其余直接是一处资源。
                        builder: (_) => matter.sourceType == 1
                            ? AppPages.reserveHall.of(ReserveHallPage(hallId: matter.id, title: matter.name), data: matter.id)
                            : AppPages.reserveRoom.of(ReserveResourcePage(resourceId: matter.id, title: matter.name), data: matter.id),
                      ),
                    ),
                  )
                else if (matter case HallLinkMatter(reserveHallId: final int hallId))
                  RucButton(
                    label: l10n.hallApply,
                    primary: true,
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => AppPages.reserveHall.of(ReserveHallPage(hallId: hallId, title: matter.name), data: hallId),
                      ),
                    ),
                  )
                else
                  RucButton(
                    label: l10n.hallApply,
                    icon: Icons.north_east_rounded,
                    primary: true,
                    onPressed: () => openInApp(context, url, matter.name, refresh: [hallApplicationsProvider]),
                  ),
              ],
            ),
          },
        ),
        children: [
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

/// 一项事项一行：左边是事项的图标，右边是名字。不挂主管部门：部门在事项页里看。
///
/// 图标按名称归类（[matterKind]），同一类长得一样；学校自带的图标风格不一、带光晕，
/// 不用。归不上类的，用名字的第一个字放在中性的淡底上。
class HallMatterIconRow extends StatelessWidget {
  const HallMatterIconRow({super.key, required this.matter});

  final HallMatter matter;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final kind = matterKind(matter.name);
    final tint = kind == null ? null : c.courses[kind.tint % c.courses.length];
    final badge = Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: ShapeDecoration(color: tint?.surface ?? c.surfaceMuted, shape: rucShape(Radii.control)),
      child: switch (kind) {
        final kind? => Icon(kind.icon, size: 22, color: tint!.text),
        null => Text(matter.name.characters.first, style: t.rowTitle.copyWith(color: c.textSecondary)),
      },
    );
    return InkWell(
      onTap: () => openHallMatter(context, matter),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
        child: Row(
          children: [
            badge,
            const SizedBox(width: Gap.m),
            Expanded(
              child: Text(matter.name, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: Gap.xs),
            Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// 一组事项，一项一行（[HallMatterIconRow]）。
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
            child: HallMatterIconRow(matter: matter),
          ),
      ],
    );
  }
}
