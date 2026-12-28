import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/portal.dart';
import '../../systems/portal/notice.dart';
import '../async_view.dart';
import '../format.dart';
import 'notice_filter_sheet.dart';
import 'open_notice.dart';

/// 通知公告的完整列表，带筛选。
///
/// 两万多条，只能翻页取，每页是 [noticePageProvider] 的一份。快划到底部前一屏
/// 就自动多要一页；只有前面各页都到齐了才会再要，所以同一时刻只有一个请求在飞。
/// 某一页失败时停在那里，不因为滚到底而重发；连不上的由 `ref.source` 退避着自己恢复，
/// 别的错让用户按重试。
class NoticeListPage extends ConsumerStatefulWidget {
  const NoticeListPage({super.key});

  @override
  ConsumerState<NoticeListPage> createState() => _NoticeListPageState();
}

class _NoticeListPageState extends ConsumerState<NoticeListPage> {
  NoticeQuery _query = const NoticeQuery();
  final _keyword = TextEditingController();

  /// 要显示几页。
  int _pages = 1;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  /// 换筛选条件就是换一份列表，从第一页重来。
  void _apply(NoticeQuery query) => setState(() {
        _query = query;
        _pages = 1;
      });

  void _clear() {
    _keyword.clear();
    _apply(const NoticeQuery());
  }

  /// 下拉刷新：从第一页重来，后面几页滚到时再取。
  Future<void> _refresh() async {
    final query = _query;
    for (var page = 1; page <= _pages; page++) {
      ref.invalidate(noticePageProvider((page, query)));
    }
    setState(() => _pages = 1);
    try {
      await ref.read(noticePageProvider((1, query)).future);
    } on Object {
      // 没取到的原因由列表自己说。
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    // 分类与部门清单。取不到不影响看列表，只是筛不了。
    final filters = ref.watch(noticeFiltersProvider).value;
    final first = ref.watch(noticePageProvider((1, _query)));

    final loaded = first.showsValue && first.requireValue.items.isNotEmpty
        ? _loaded(first.requireValue)
        : null;

    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          // 只认列表本身的滚动；分类胶囊那一排横向滚动也会发通知。
          if (notification.depth == 0 && loaded != null) {
            _maybeLoadMore(notification, first.requireValue, loaded);
          }
          // 不拦截通知，滚动条与顶栏还要用它。
          return false;
        },
        child: RucPage(
          title: l10n.cardNotices,
          // 清单没取到就筛不了，此时不摆一个点了没反应的按钮。
          actions: [
            if (filters != null)
              RucBarAction(
                icon: Icons.tune,
                tooltip: l10n.filterTitle,
                badge: _query.hasSheetFilters,
                onPressed: () => _openFilters(filters),
              ),
          ],
          pinned: _header(context, filters),
          onRefresh: _refresh,
          // [_loaded] 要 watch 后面几页，直接在 build 里调用，订阅记在这一页上。
          slivers: [
            RucSliverSwitcher(
              on: (_query, !first.showsValue ? #waiting : loaded == null ? #empty : #list),
              slivers: [
                if (!first.showsValue)
                  SliverToBoxAdapter(
                    child: RucAsync(
                      value: first,
                      onRetry: () =>
                          ref.invalidate(noticePageProvider((1, _query))),
                      data: (_) => const SizedBox.shrink(),
                    ),
                  )
                else if (loaded == null)
                  SliverToBoxAdapter(
                    child: _query.isEmpty
                        ? RucMessage(text: l10n.noticesEmpty)
                        : RucMessage(
                            icon: Icons.search_off_rounded,
                            text: l10n.noticesNoMatch,
                            actionLabel: l10n.filterClear,
                            onAction: _clear,
                          ),
                  )
                else
                  ..._list(context, first.requireValue, loaded),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, NoticeFilters? filters) {
    final l10n = L10n.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
          child: RucSearchField(
            controller: _keyword,
            hint: l10n.noticeSearchHint,
            onSubmitted: (value) => _apply(_query.withKeyword(value.trim())),
            onPage: true,
          ),
        ),
        // 清单取不到就只剩搜索，不摆一排点不动的空胶囊。
        RucMaybe(
          child: filters == null
              ? null
              : SizedBox(
                  height: 44 + Gap.m,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
                    children: [
                      RucChip(
                        label: l10n.filterAll,
                        selected: _query.category == null,
                        onPressed: () => _apply(_query.withCategory(null)),
                      ),
                      for (final category in filters.categories) ...[
                        const SizedBox(width: Gap.s),
                        RucChip(
                          label: category.name,
                          selected: _query.category?.id == category.id,
                          onPressed: () => _apply(_query.withCategory(category)),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Future<void> _openFilters(NoticeFilters filters) async {
    final next =
        await editNoticeFilters(context, filters: filters, query: _query);
    // 划走面板返回 null，那是「没改」。
    if (next == null || !mounted) return;
    _apply(next);
  }

  /// 已经到齐的条目，以及第一个还没到（或失败）的那一页。
  ///
  /// 第二页起接在后面；没到的那一页停在底部显示它的状态。
  _Loaded _loaded(NoticePage first) {
    final items = [..._items(first)];
    // 各页不是同一刻取的，中间发了新通知，上一页末尾的会在下一页开头再出现一次。
    final seen = {for (final n in items) n.id};
    var fetched = items.length;
    for (var page = 2; page <= _pages; page++) {
      final next = ref.watch(noticePageProvider((page, _query)));
      if (!next.showsValue) {
        return (items: items, fetched: fetched, pending: next, pendingPage: page, shown: _pages);
      }
      final more = _items(next.requireValue);
      fetched += more.length;
      items.addAll([for (final n in more) if (seen.add(n.id)) n]);
    }
    return (items: items, fetched: fetched, pending: null, pendingPage: 0, shown: _pages);
  }

  /// 照这台手机上看过的，把取来的这一页标成已读。
  List<Notice> _items(NoticePage page) => page.withRead(ref.watch(readNoticesProvider)).items;

  void _maybeLoadMore(
      ScrollNotification notification, NoticePage first, _Loaded loaded) {
    // 提前一屏开始取，让下一页在滑到底之前就到位。重建之前同一帧里会来好几个通
    // 知，只认第一个，免得一口气要好几页。
    if (notification.metrics.extentAfter < 800 &&
        loaded.pending == null &&
        _pages == loaded.shown &&
        loaded.fetched < first.total) {
      setState(() => _pages = loaded.shown + 1);
    }
  }

  List<Widget> _list(BuildContext context, NoticePage first, _Loaded loaded) {
    final l10n = L10n.of(context);
    final (:items, :fetched, :pending, :pendingPage, shown: _) = loaded;
    return [
      // 刷新后新来的几条从顶上展开；接着取的一页直接续上，原来的行不动。
      RucSliverChanges(
        items: items,
        idOf: (n) => n.id,
        builder: (context, notice, index, count) => RucGroupedItem(
          first: index == 0,
          // 已经取到的连成一组白底；后面还有页时，底边先不收圆角。
          last: index == count - 1 && fetched >= first.total,
          child: PluginWrap.item(
            point: noticeItem,
            rowInset: Gap.l,
            data: notice,
            onOpen: () => openNotice(context, notice),
            builder: (context, item) => RucListRow(
              title: item.text('title', notice.title),
              titleStyle: item.title(context.type.rowTitle),
              titleEnd: item.titleEnd(),
              below: item.belowInfo(),
              meta: l10n.noticeMeta(
                  item.text('org', notice.org), formatMoment(l10n, notice.publishedAt)),
              badge: notice.pinned ? l10n.noticePinned : null,
              marked: !notice.read,
              onTap: () => openNotice(context, notice),
            ),
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        sliver: SliverToBoxAdapter(
          child: RucSwitcher(
            child: pending == null && fetched >= first.total
                ? Padding(
                    padding: const EdgeInsets.all(Gap.l),
                    child: Text(l10n.noticesAllLoaded(first.total),
                        style: context.type.rowMeta, textAlign: TextAlign.center),
                  )
                // 还有下一页，但滚动还没触发取数时也画转圈，不放按钮：下一页是自动来的。
                : RucAsync(
                    value: pending ?? const AsyncLoading<NoticePage>(),
                    onRetry: () =>
                        ref.invalidate(noticePageProvider((pendingPage, _query))),
                    data: (_) => const SizedBox.shrink(),
                  ),
          ),
        ),
      ),
    ];
  }
}

typedef _Loaded = ({
  List<Notice> items,

  /// 各页一共给了几条，算上重复的：还有没有下一页看它。
  int fetched,
  AsyncValue<NoticePage>? pending,
  int pendingPage,
  int shown,
});
