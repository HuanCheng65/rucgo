import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hall.dart';
import '../../systems/hall/guide.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../failure.dart';
import '../browser/browser.dart';
import 'guide_view.dart';
import 'hall_matter_page.dart';

/// 一个专题（如「证明类业务办理」）：说明，下面按组列出事项。
class HallTopicPage extends ConsumerWidget {
  const HallTopicPage({super.key, required this.topicId, required this.title});

  final int topicId;

  /// 首页上这个专题的名字，加载出来之前就显示。
  final String title;

  static final _base = Uri.parse('https://service.ruc.edu.cn/');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.type;
    final topic = ref.watch(hallTopicProvider(topicId));
    final catalog = ref.watch(hallMattersProvider);
    return Scaffold(
      body: RucPage(
        title: title,
        longTitle: true,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: topic,
            onRetry: () => ref.invalidate(hallTopicProvider(topicId)),
            data: (topic) => RucAsync(
              value: catalog,
              onRetry: () => ref.invalidate(hallMattersProvider),
              data: (catalog) {
                final byRef = {for (final m in catalog) m.ref: m};
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (topic.description.trim().isNotEmpty) _html(topic.description),
                    for (final group in topic.groups) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, Gap.s),
                        child: Text(group.name, style: t.label),
                      ),
                      if (group.description.trim().isNotEmpty) _html(group.description),
                      for (final (i, item) in group.items.indexed)
                        RucGroupedItem(
                          first: i == 0,
                          last: i == group.items.length - 1,
                          child: _item(context, item, byRef),
                        ),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _html(String html) {
    try {
      return GuideView(blocks: parseGuide(html, base: _base));
    } on FormatException catch (error) {
      return RucFailure(error: error, onRetry: null);
    }
  }

  /// 关联的事项在自己的目录里就原生打开；不在（专题面向全校，有的事项当前身份
  /// 办不了）就与网页一样打开事项的网页详情，由网页说明能否办理。
  Widget _item(BuildContext context, HallTopicItem item, Map<HallMatterRef, HallMatter> byRef) {
    final (VoidCallback onTap, bool external) = switch (item) {
      HallTopicMatter(:final ref) when byRef[ref] != null => (() => openHallMatter(context, byRef[ref]!), false),
      HallTopicMatter(:final id) => (
          () => openInApp(context, Uri.parse('https://service.ruc.edu.cn/v2/matter/detail?id=$id'), item.name, refresh: [hallApplicationsProvider]),
          true,
        ),
      HallTopicLink(:final url) => (() => openInApp(context, url, item.name, refresh: [hallApplicationsProvider]), true),
    };
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(child: Text(item.name, style: t.rowTitle)),
            const SizedBox(width: Gap.xs),
            Icon(external ? Icons.north_east_rounded : Icons.chevron_right, size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// 全部事项：按分类看，第一项「全部」按全校访问量排。
///
/// 一项事项常挂在好几个分类下（「学生教学活动请假」挂了全部八个），分类只是换个
/// 角度找，不是互斥的归类。
class HallAllMattersPage extends ConsumerStatefulWidget {
  const HallAllMattersPage({super.key});

  @override
  ConsumerState<HallAllMattersPage> createState() => _HallAllMattersPageState();
}

class _HallAllMattersPageState extends ConsumerState<HallAllMattersPage> {
  /// 选中的分类；null 是「全部」。
  int? _tag;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final catalog = ref.watch(hallMattersProvider);
    final tags = ref.watch(hallTagsProvider);
    return Scaffold(
      body: RucPage(
        title: l10n.hallAllMatters,
        longTitle: true,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: tags,
            onRetry: () => ref.invalidate(hallTagsProvider),
            data: (tags) => RucAsync(
              value: catalog,
              onRetry: () => ref.invalidate(hallMattersProvider),
              data: (catalog) {
                final shown = _tag == null
                    ? catalog
                    : tags.firstWhere((e) => e.tag.id == _tag).matters;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
                      child: Row(
                        spacing: Gap.s,
                        children: [
                          RucChip(
                            label: l10n.hallAll,
                            selected: _tag == null,
                            onPressed: () => setState(() => _tag = null),
                          ),
                          for (final e in tags)
                            RucChip(
                              label: e.tag.name,
                              selected: _tag == e.tag.id,
                              onPressed: () => setState(() => _tag = e.tag.id),
                            ),
                        ],
                      ),
                    ),
                    // 换分类是换了一组事项，淡入淡出，不硬切。
                    RucSwitcher(
                      child: KeyedSubtree(
                        key: ValueKey(_tag),
                        child: shown.isEmpty
                            ? RucMessage(text: l10n.hallNoMatters)
                            : HallMatterGroup(matters: shown),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
