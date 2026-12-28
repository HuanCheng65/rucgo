import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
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
/// 门户的站点顺序）。哪些排在前面在打开这一页、换一类、改搜索词时定下：点了「订阅」
/// 只有按钮变，那一行留在原处，按错了在同一个地方再按一次就行。
///
/// 搜索在本地筛名字与单位，不分大小写，逐字生效。写了词就三类一起找，各成一组：人知道
/// 的是名字，不一定知道它算哪一类。
class NewsSourcesPage extends ConsumerStatefulWidget {
  const NewsSourcesPage({super.key});

  @override
  ConsumerState<NewsSourcesPage> createState() => _NewsSourcesPageState();
}

class _NewsSourcesPageState extends ConsumerState<NewsSourcesPage> {
  final _query = TextEditingController();
  NewsSourceKind _kind = NewsSourceKind.site;

  /// 排在前面的那几个，见类注释。
  late List<NewsSource> _mine;
  String _searched = '';

  @override
  void initState() {
    super.initState();
    _mine = ref.read(newsSubscriptionsProvider);
    _query.addListener(() {
      final query = _query.text.trim().toLowerCase();
      if (query == _searched) return;
      setState(() {
        _searched = query;
        _mine = ref.read(newsSubscriptionsProvider);
      });
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final kinds = _searched.isEmpty ? [_kind] : NewsSourceKind.values;
    final sources = {for (final kind in kinds) kind: _sources(kind)};

    return Scaffold(
      body: RucPage(
        title: l10n.newsManage,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        pinned: _header(context),
        slivers: [
          // 换一类、开始搜、取到了，整块交替；接着打字时结果直接换。
          RucSliverSwitcher(
            on: (_searched.isEmpty ? _kind : null, sources.values.where((s) => s.hasValue).length),
            slivers: [
              ..._list(context, {
                for (final MapEntry(:key, :value) in sources.entries)
                  key: ?value.value,
              }, settled: sources.values.every((s) => s.hasValue)),
              // 一类取不到，不耽误别的几类先列出来。
              for (final MapEntry(key: kind, value: source) in sources.entries)
                if (!source.hasValue)
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (kinds.length > 1) _title(_kindLabel(l10n, kind)),
                        RucAsync(
                          value: source,
                          onRetry: () => switch (kind) {
                            NewsSourceKind.site => ref.invalidate(siteCatalogProvider),
                            NewsSourceKind.wechat => ref.invalidate(wechatAccountsProvider),
                            NewsSourceKind.column => ref.invalidate(portalColumnsProvider),
                          },
                          data: (_) => const SizedBox.shrink(),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
          const SliverToBoxAdapter(child: SizedBox(height: Gap.xxl)),
        ],
      ),
    );
  }

  AsyncValue<List<NewsSource>> _sources(NewsSourceKind kind) => switch (kind) {
        NewsSourceKind.site => ref
            .watch(siteCatalogProvider)
            .whenData((catalog) => [for (final c in catalog.channels) c.source]),
        NewsSourceKind.wechat => ref.watch(wechatAccountsProvider),
        NewsSourceKind.column => ref.watch(portalColumnsProvider),
      };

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
        // 写了词就三类一起找，这时分类没有用。
        RucExpand(
          open: _searched.isEmpty,
          builder: (_) => SizedBox(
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
                    onPressed: () => setState(() {
                      _kind = kind;
                      _mine = ref.read(newsSubscriptionsProvider);
                    }),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// [settled] 是要列的几类都取到了：没到齐时不急着说没有。
  List<Widget> _list(BuildContext context, Map<NewsSourceKind, List<NewsSource>> all, {required bool settled}) {
    final l10n = L10n.of(context);
    final searching = _searched.isNotEmpty;
    final keys = {for (final s in _mine) s.key};
    bool matches(NewsSource s) =>
        !searching || s.unit.toLowerCase().contains(_searched) || s.name.toLowerCase().contains(_searched);

    final mine = [for (final s in _mine) if ((searching || s.kind == _kind) && matches(s)) s];
    final rest = {
      for (final MapEntry(:key, :value) in all.entries)
        key: [for (final s in value) if (!keys.contains(s.key) && matches(s)) s],
    }..removeWhere((_, sources) => sources.isEmpty);

    if (mine.isEmpty && rest.isEmpty) {
      return [if (settled) SliverToBoxAdapter(child: RucMessage(text: l10n.newsNoMatch))];
    }
    return [
      if (mine.isNotEmpty) ..._group(context, l10n.newsSubscribed, mine),
      // 不在搜索、又没有订阅时只有这一组，它是什么上面的胶囊已经说了，不再加小标题。
      for (final MapEntry(:key, :value) in rest.entries)
        ..._group(context, mine.isEmpty && !searching ? null : _kindLabel(l10n, key), value),
    ];
  }

  Widget _title(String? title) => Padding(
        padding: EdgeInsets.fromLTRB(pageInset + Gap.xs, title == null ? Gap.s : Gap.xl, pageInset, Gap.s),
        child: title == null ? null : Text(title, style: context.type.label),
      );

  List<Widget> _group(BuildContext context, String? title, List<NewsSource> sources) {
    final on = {for (final s in ref.watch(newsSubscriptionsProvider)) s.key};
    return [
      SliverToBoxAdapter(child: _title(title)),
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
                subscribed: on.contains(source.key),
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
      child: TweenAnimationBuilder<double>(
        // 0 是没订阅，有浅灰底；1 是订阅了，底淡掉。
        tween: Tween(end: subscribed ? 1 : 0),
        duration: Motion.press,
        curve: Motion.pressCurve,
        builder: (context, on, child) => Material(
          color: c.surfaceMuted.withValues(alpha: c.surfaceMuted.a * (1 - on)),
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onPressed();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36, minWidth: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.m),
              // 「已订阅」比「订阅」宽：右边不动，往左让出来。
              child: RucResize(
                fast: true,
                alignment: Alignment.centerRight,
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.center,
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
      ),
    );
  }
}
