import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../state/hall.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import 'hall_applications_page.dart';
import 'hall_matter_page.dart';
import 'hall_messages_page.dart';
import 'hall_topic_page.dart';
import 'matter_icons.dart';

/// 网上办事大厅。
///
/// 上面是与自己有关的：我的申请、通知消息，有待办时还有待办。下面照网页手机端
/// 首页：搜索、专题服务、按人群推荐（学生服务、教工服务、便民服务）；另有「全部
/// 事项」，对应网页的大厅页，按分类看。专题服务放在人群推荐之上，不像网页那样
/// 放在后面：推荐一栏有三十来项，放前面专题就沉到底了。
class HallPage extends ConsumerStatefulWidget {
  const HallPage({super.key});

  @override
  ConsumerState<HallPage> createState() => _HallPageState();
}

class _HallPageState extends ConsumerState<HallPage> {
  final _keyword = TextEditingController();
  String _query = '';

  /// 人群推荐选中的一栏：0 学生服务，1 教工服务，2 便民服务。网页总是先显示学生服务。
  int _crowd = 0;

  /// 最近一次显示的待办件数。待办清空以后那一行收起，收起的途中还画它。
  int _todo = 0;

  @override
  void initState() {
    super.initState();
    _keyword.addListener(() => setState(() => _query = _keyword.text.trim()));
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final counts = ref.watch(hallCountsProvider).value;
    final ongoing = ref.watch(hallApplicationsProvider).value?.where((a) => a.ongoing).length;
    final updated = ref.watch(hallUpdatesProvider).value?.isNotEmpty ?? false;

    final todo = counts != null && counts.todo > 0;
    if (todo) _todo = counts.todo;
    return Scaffold(
      body: RucPage(
        title: l10n.featureHall,
        onRefresh: () async {
          ref
            ..invalidate(hallCountsProvider)
            ..invalidate(hallApplicationsProvider)
            ..invalidate(hallCatalogProvider)
            ..invalidate(hallHomeProvider);
          await ref.read(hallHomeProvider.future);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 主角：与自己有关的进度，两块数字磁贴。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Row(
              spacing: Gap.m,
              children: [
                Expanded(
                  child: _CountTile(
                    label: l10n.hallApplications,
                    figure: ongoing,
                    unit: l10n.hallOngoingUnit,
                    marked: updated,
                    inverse: true,
                    onTap: () => _push(AppPages.applications(const HallApplicationsPage())),
                  ),
                ),
                Expanded(
                  child: _CountTile(
                    label: l10n.hallMessages,
                    figure: counts?.unreadMessages,
                    unit: l10n.hallUnreadUnit,
                    marked: (counts?.unreadMessages ?? 0) > 0,
                    onTap: () => _push(const HallMessagesPage()),
                  ),
                ),
              ],
            ),
          ),
          // 待办的行没有见过样本，先不做原生清单，有待办时打开网页的待办页。计数回来以后
          // 展开，不是一下子插进来、把下面的搜索框顶下去。
          RucExpand(
            open: todo,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(top: Gap.s),
              child: RucGroupedItem(
                first: true,
                last: true,
                child: _Entry(
                  title: l10n.hallTodo,
                  trailing: l10n.hallCount(_todo),
                  marked: true,
                  external: true,
                  onTap: () =>
                      openInApp(context, Uri.parse('https://service.ruc.edu.cn/v2/matter/todo'), l10n.hallTodo, refresh: [hallApplicationsProvider]),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, Gap.m),
            child: RucSearchField(controller: _keyword, hint: l10n.hallSearchHint, onSubmitted: (_) {}, onPage: true),
          ),
          // 首页内容与搜索结果之间淡入淡出。逐字筛选时结果原地更新，不再过渡。
          RucSwitcher(
            child: KeyedSubtree(
              key: ValueKey(_query.isEmpty),
              child: _query.isNotEmpty
                  ? RucAsync(
                      value: ref.watch(hallMattersProvider),
                      onRetry: () => ref.invalidate(hallCatalogProvider),
                      data: (matters) => _search(context, matters),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        RucAsync(
                          value: ref.watch(hallHomeProvider),
                          onRetry: () => ref.invalidate(hallHomeProvider),
                          data: (home) => _home(context, home),
                        ),
                        const SizedBox(height: Gap.s),
                        RucGroupedItem(
                          first: true,
                          last: true,
                          child: _Entry(
                            title: l10n.hallAllMatters,
                            trailing: switch (ref.watch(hallMattersProvider).value) {
                              final all? => l10n.hallCount(all.length),
                              null => null,
                            },
                            marked: false,
                            onTap: () => _push(const HallAllMattersPage()),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// 搜全部事项。事项不到一百项，一次建完，不必按需建行。
  Widget _search(BuildContext context, List<HallMatter> all) {
    final l10n = L10n.of(context);
    // 不分大小写：事项名里有 VPN、IT 这类。
    final query = _query.toLowerCase();
    bool hit(String text) => text.toLowerCase().contains(query);
    final hits = [
      for (final m in all)
        if (hit(m.name) || m.departments.any(hit)) m,
    ];
    if (hits.isEmpty) return RucMessage(text: l10n.hallNoMatch(_query));
    return HallMatterGroup(matters: hits);
  }

  Widget _home(BuildContext context, HallHome home) {
    final l10n = L10n.of(context);
    final t = context.type;
    final crowd = home.crowds[_crowd];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (home.topics.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, Gap.s),
            child: Text(l10n.hallTopics, style: t.label),
          ),
          _TopicGrid(topics: home.topics),
        ],
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, Gap.m),
          child: Row(
            spacing: Gap.s,
            children: [
              for (final (i, label) in [l10n.hallCrowdStudents, l10n.hallCrowdStaff, l10n.hallCrowdPublic].indexed)
                RucChip(label: label, selected: _crowd == i, onPressed: () => setState(() => _crowd = i)),
            ],
          ),
        ),
        // 换一栏是换了一组事项，淡入淡出，不硬切。
        RucSwitcher(
          child: KeyedSubtree(
            key: ValueKey(_crowd),
            child: crowd.isEmpty ? RucMessage(text: l10n.hallNoMatters) : HallMatterGroup(matters: crowd),
          ),
        ),
      ],
    );
  }
}

/// 一块数字磁贴：名字在上，大号数字加单位在下。[inverse] 的整块反色，一屏只给一块。
class _CountTile extends StatelessWidget {
  const _CountTile({
    required this.label,
    required this.figure,
    required this.unit,
    required this.marked,
    required this.onTap,
    this.inverse = false,
  });

  final String label;
  final int? figure;
  final String unit;

  /// 有新东西：名字旁挂一个圆点。
  final bool marked;
  final VoidCallback onTap;
  final bool inverse;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final base = context.colors;
    final c = inverse ? base.inverse : base;
    return RucPressScale(
      scale: 0.97,
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(label, style: t.label.copyWith(color: c.textSecondary)),
                    ),
                    const SizedBox(width: Gap.xs),
                    RucUnreadDot(color: base.brand, shown: marked),
                  ],
                ),
                const SizedBox(height: Gap.m),
                SizedBox(
                  height: 40,
                  child: RucRollingNumber(
                    value: figure,
                    style: t.figureL.copyWith(color: c.textPrimary),
                    unit: unit,
                    unitStyle: t.unit.copyWith(color: c.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 专题：2×2 的色块，一块一个专题。颜色取课表色板里色相拉开的四档。
class _TopicGrid extends StatelessWidget {
  const _TopicGrid({required this.topics});

  final List<HallMatter> topics;

  /// 没归上类的专题轮流用的四档：蓝、绿、琥珀、紫。
  static const _fallback = [12, 7, 3, 16];

  @override
  Widget build(BuildContext context) {
    final palette = context.colors.courses;
    final tiles = [
      for (final (i, topic) in topics.indexed)
        if (matterKind(topic.name) case final kind)
          _topicTile(
            context,
            topic,
            kind?.icon,
            palette[(kind?.tint ?? _fallback[i % _fallback.length]) % palette.length],
          ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Column(
        spacing: Gap.s,
        children: [
          for (var i = 0; i < tiles.length; i += 2)
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: Gap.s,
                children: [
                  Expanded(child: tiles[i]),
                  Expanded(
                    child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _topicTile(BuildContext context, HallMatter topic, IconData? icon, CourseTint tint) => RucPressScale(
    scale: 0.97,
    child: Material(
      color: tint.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openHallMatter(context, topic),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 108),
          child: Padding(
            padding: const EdgeInsets.all(Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (icon != null) Icon(icon, size: 26, color: tint.text) else const SizedBox.shrink(),
                const SizedBox(height: Gap.m),
                Text(
                  topic.name,
                  style: context.type.barTitle.copyWith(color: tint.text),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// 上面那一组里的一行：名字与右侧计数。[marked] 时计数用品牌色，表示有新东西。
class _Entry extends StatelessWidget {
  const _Entry({
    required this.title,
    required this.trailing,
    required this.marked,
    required this.onTap,
    this.external = false,
  });

  final String title;
  final String? trailing;
  final bool marked;
  final VoidCallback onTap;

  /// 点了打开的是网页，行尾用 ↗ 说明，与服务页的网页条目一致。
  final bool external;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(child: Text(title, style: t.rowTitle)),
            // 计数取到以后才有：淡入，不凭空冒出来。数变了原地更新。
            RucSwitcher(
              alignment: Alignment.centerRight,
              child: switch (trailing) {
                final String text =>
                  RucNumberText(text, key: const ValueKey(true), style: t.rowMeta.copyWith(color: marked ? c.brand : null)),
                null => const SizedBox.shrink(key: ValueKey(false)),
              },
            ),
            const SizedBox(width: Gap.xs),
            Icon(external ? Icons.north_east_rounded : Icons.chevron_right, size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}
