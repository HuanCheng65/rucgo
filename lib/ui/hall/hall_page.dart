import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hall.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../web_page.dart';
import 'hall_applications_page.dart';
import 'hall_matter_page.dart';
import 'hall_messages_page.dart';

/// 网上办事大厅。
///
/// 上面是与自己有关的：我的申请、通知消息，有待办时还有待办；下面是全部事项，
/// 可搜索，按全校访问量排。分类（「生活服务」「IT服务」……）不做成筛选：学校给
/// 每个事项挂的分类多达七个，按分类筛等于不筛。
class HallPage extends ConsumerStatefulWidget {
  const HallPage({super.key});

  @override
  ConsumerState<HallPage> createState() => _HallPageState();
}

class _HallPageState extends ConsumerState<HallPage> {
  final _keyword = TextEditingController();
  String _query = '';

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

  void _push(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final counts = ref.watch(hallCountsProvider).value;
    final ongoing = ref.watch(hallApplicationsProvider).value?.where((a) => a.ongoing).length;
    final updated = ref.watch(hallUpdatesProvider).value?.isNotEmpty ?? false;

    final mine = [
      _Entry(
        title: l10n.hallApplications,
        trailing: ongoing == null || ongoing == 0 ? null : l10n.hallOngoingCount(ongoing),
        marked: updated,
        onTap: () => _push(const HallApplicationsPage()),
      ),
      _Entry(
        title: l10n.hallMessages,
        trailing: counts == null || counts.unreadMessages == 0
            ? null
            : l10n.hallUnreadCount(counts.unreadMessages),
        marked: (counts?.unreadMessages ?? 0) > 0,
        onTap: () => _push(const HallMessagesPage()),
      ),
      // 待办的行没有见过样本，先不做原生清单，有待办时打开网页的待办页。
      if (counts != null && counts.todo > 0)
        _Entry(
          title: l10n.hallTodo,
          trailing: l10n.hallCount(counts.todo),
          marked: true,
          external: true,
          onTap: () => openInApp(context, Uri.parse('https://service.ruc.edu.cn/v2/matter/todo'), l10n.hallTodo),
        ),
    ];

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            ref
              ..invalidate(hallCountsProvider)
              ..invalidate(hallApplicationsProvider)
              ..invalidate(hallMattersProvider);
            await ref.read(hallMattersProvider.future);
          },
          child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            RucPageHeader(title: l10n.featureHall),
            for (final (i, entry) in mine.indexed)
              RucGroupedItem(first: i == 0, last: i == mine.length - 1, child: entry),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, Gap.m),
              child: RucSearchField(
                controller: _keyword,
                hint: l10n.hallSearchHint,
                onSubmitted: (_) {},
                onPage: true,
              ),
            ),
            RucAsync(
              value: ref.watch(hallMattersProvider),
              onRetry: () => ref.invalidate(hallMattersProvider),
              data: (matters) => _matters(context, matters),
            ),
          ],
          ),
        ),
      ),
    );
  }

  /// 事项不到一百项，一次建完，不必按需建行。
  Widget _matters(BuildContext context, List<HallMatter> all) {
    final l10n = L10n.of(context);
    final hits = _query.isEmpty
        ? all
        : [
            for (final m in all)
              if (m.name.contains(_query) || m.departments.any((d) => d.contains(_query))) m,
          ];
    if (hits.isEmpty) return RucMessage(text: l10n.hallNoMatch(_query));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, matter) in hits.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == hits.length - 1,
            child: RucListRow(
              title: matter.name,
              meta: matter.departments.join('、'),
              onTap: () => _push(HallMatterPage(matter: matter)),
            ),
          ),
      ],
    );
  }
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
            if (trailing case final String text)
              Text(text, style: t.rowMeta.copyWith(color: marked ? c.brand : null)),
            const SizedBox(width: Gap.xs),
            Icon(external ? Icons.north_east_rounded : Icons.chevron_right,
                size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}
