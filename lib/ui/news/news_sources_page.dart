import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/news.dart';
import '../../systems/news/news.dart';
import '../async_view.dart';

/// 管理订阅：学院官网、公众号、新闻栏目三类来源，各列一份，点按钮订阅或退订。
///
/// 订阅的在前，其余照来源自己的顺序（官网按目录，公众号按粉丝数，新闻栏目按
/// 门户的站点顺序）。搜索在本地筛名字与单位，逐字生效：清单都已在手里，不必等
/// 提交。
class NewsSourcesPage extends ConsumerStatefulWidget {
  const NewsSourcesPage({super.key});

  @override
  ConsumerState<NewsSourcesPage> createState() => _NewsSourcesPageState();
}

class _NewsSourcesPageState extends ConsumerState<NewsSourcesPage> {
  final _query = TextEditingController();
  NewsSourceKind _kind = NewsSourceKind.site;

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final AsyncValue<List<NewsSource>> sources = switch (_kind) {
      NewsSourceKind.site => ref.watch(siteCatalogProvider).whenData(
          (catalog) => [for (final c in catalog.channels) c.source]),
      NewsSourceKind.wechat => ref.watch(wechatAccountsProvider),
      NewsSourceKind.column => ref.watch(portalColumnsProvider),
    };

    return Scaffold(
      body: RucPage(
        title: l10n.newsManage,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        pinned: _header(context),
        slivers: [
          if (!sources.hasValue)
            SliverToBoxAdapter(
              child: RucAsync(
                value: sources,
                onRetry: () => switch (_kind) {
                  NewsSourceKind.site => ref.invalidate(siteCatalogProvider),
                  NewsSourceKind.wechat => ref.invalidate(wechatAccountsProvider),
                  NewsSourceKind.column => ref.invalidate(portalColumnsProvider),
                },
                data: (_) => const SizedBox.shrink(),
              ),
            )
          else
            ..._list(context, sources.requireValue),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    final l10n = L10n.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
          child: RucSearchField(
            controller: _query,
            hint: l10n.newsSearchSources,
            onSubmitted: (_) {},
            onPage: true,
          ),
        ),
        SizedBox(
          height: 44 + Gap.m,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
            children: [
              for (final (i, kind) in NewsSourceKind.values.indexed) ...[
                if (i > 0) const SizedBox(width: Gap.s),
                RucChip(
                  label: _kindLabel(l10n, kind),
                  selected: _kind == kind,
                  onPressed: () => setState(() => _kind = kind),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _list(BuildContext context, List<NewsSource> all) {
    final l10n = L10n.of(context);
    final subscribed = ref.watch(newsSubscriptionsProvider);
    final keys = {for (final s in subscribed) s.key};
    final query = _query.text.trim();
    bool matches(NewsSource s) =>
        query.isEmpty || s.unit.contains(query) || s.name.contains(query);

    final mine = [for (final s in subscribed) if (s.kind == _kind && matches(s)) s];
    final rest = [for (final s in all) if (!keys.contains(s.key) && matches(s)) s];

    if (mine.isEmpty && rest.isEmpty) {
      return [SliverToBoxAdapter(child: RucMessage(text: l10n.newsNoMatch))];
    }
    return [
      if (mine.isNotEmpty) ..._group(context, l10n.newsSubscribed, mine, true),
      // 没有订阅时只有这一组，它是什么上面的胶囊已经说了，不再加小标题。
      if (rest.isNotEmpty)
        ..._group(context, mine.isEmpty ? null : _kindLabel(l10n, _kind), rest, false),
      const SliverToBoxAdapter(child: SizedBox(height: Gap.xxl)),
    ];
  }

  List<Widget> _group(
      BuildContext context, String? title, List<NewsSource> sources, bool on) {
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              pageInset + Gap.xs, title == null ? Gap.s : Gap.xl, pageInset, Gap.s),
          child: title == null ? null : Text(title, style: context.type.label),
        ),
      ),
      SliverList.builder(
        itemCount: sources.length,
        itemBuilder: (context, index) {
          final source = sources[index];
          return RucGroupedItem(
            first: index == 0,
            last: index == sources.length - 1,
            child: RucListRow(
              // 单位在前：「通知公告」满屏都是，认得出是哪一个的是单位名。公众号的
              // 单位就是它自己，不重复写。
              title: source.unit,
              meta: source.unit == source.name ? null : source.name,
              trailing: _SubscribeButton(
                name: source.label,
                subscribed: on,
                onPressed: () =>
                    ref.read(newsSubscriptionsProvider.notifier).toggle(source),
              ),
            ),
          );
        },
      ),
    ];
  }

  static String _kindLabel(L10n l10n, NewsSourceKind kind) => switch (kind) {
        NewsSourceKind.site => l10n.newsKindSites,
        NewsSourceKind.wechat => l10n.newsKindWechat,
        NewsSourceKind.column => l10n.newsKindColumns,
      };
}

/// 订阅按钮：未订阅时是浅灰底的「订阅」，订阅了变成带勾的「已订阅」。
///
/// 订阅随时可以退，所以不确认，点了就生效。
class _SubscribeButton extends StatelessWidget {
  const _SubscribeButton({
    required this.name,
    required this.subscribed,
    required this.onPressed,
  });

  final String name;
  final bool subscribed;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    // 自成一个读屏节点：不然它的说明会并进整行，读屏选不中这个按钮本身。
    return Semantics(
      container: true,
      button: true,
      label: subscribed ? l10n.newsUnsubscribeLabel(name) : l10n.newsSubscribeLabel(name),
      excludeSemantics: true,
      child: Material(
        color: subscribed ? Colors.transparent : c.surfaceMuted,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onPressed();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36, minWidth: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.m),
              child: RucSwitcher(
                fast: true,
                child: Row(
                  key: ValueKey(subscribed),
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (subscribed) ...[
                      Icon(Icons.check_rounded, size: 16, color: c.textSecondary),
                      const SizedBox(width: Gap.xs),
                    ],
                    Text(
                      subscribed ? l10n.newsSubscribed : l10n.newsSubscribe,
                      style: t.button.copyWith(
                          color: subscribed ? c.textSecondary : c.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
