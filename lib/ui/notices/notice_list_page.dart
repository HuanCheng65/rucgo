import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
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
/// 某一页失败时停在那里让用户按重试——否则一旦服务端出问题，滚到底就会变成不停地
/// 重发同一个失败请求。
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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    // 分类与部门清单。取不到不影响看列表，只是筛不了。
    final filters = ref.watch(noticeFiltersProvider).value;
    final first = ref.watch(noticePageProvider((1, _query)));

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.cardNotices),
        actions: [
          // 清单没取到就筛不了，此时不摆一个点了没反应的图标。
          if (filters != null)
            IconButton(
              onPressed: () => _openFilters(filters),
              tooltip: l10n.filterTitle,
              icon: Badge(
                isLabelVisible: _query.hasSheetFilters,
                backgroundColor: c.brand,
                smallSize: 7,
                child: const Icon(Icons.tune),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _header(context, filters),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            // [_list] 要 watch 后面几页，直接在这里调用，订阅记在这一页的 build 上。
            Expanded(
              child: !first.showsValue
                  ? RucAsync(
                      value: first,
                      onRetry: () =>
                          ref.invalidate(noticePageProvider((1, _query))),
                      data: (_) => const SizedBox.shrink(),
                    )
                  : first.requireValue.items.isEmpty
                      ? RucMessage(text: l10n.noticesEmpty)
                      : _list(context, first.requireValue),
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
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
          child: RucSearchField(
            controller: _keyword,
            hint: l10n.noticeSearchHint,
            onSubmitted: (value) => _apply(_query.withKeyword(value.trim())),
            onPage: true,
          ),
        ),
        // 清单取不到就只剩搜索，不摆一排点不动的空胶囊。
        if (filters != null)
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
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

  Widget _list(BuildContext context, NoticePage first) {
    final l10n = L10n.of(context);
    // 第二页起接在后面；第一个还没到（或失败）的那一页停在底部显示它的状态。
    final items = [...first.items];
    AsyncValue<NoticePage>? pending;
    var pendingPage = 0;
    for (var page = 2; page <= _pages; page++) {
      final next = ref.watch(noticePageProvider((page, _query)));
      if (!next.showsValue) {
        pending = next;
        pendingPage = page;
        break;
      }
      items.addAll(next.requireValue.items);
    }
    final shown = _pages;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        // 提前一屏开始取，让下一页在滑到底之前就到位。重建之前同一帧里会来好
        // 几个通知，只认第一个，免得一口气要好几页。
        if (notification.metrics.extentAfter < 800 &&
            pending == null &&
            _pages == shown &&
            items.length < first.total) {
          setState(() => _pages = shown + 1);
        }
        // 不拦截通知，滚动条一类的东西还要用它。
        return false;
      },
      child: ListView.separated(
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        itemCount: items.length + 1,
        separatorBuilder: (_, _) => Divider(
            color: context.colors.border,
            height: 0.5,
            thickness: 0.5,
            indent: Gap.l,
            endIndent: Gap.l),
        itemBuilder: (context, index) {
          if (index < items.length) {
            final notice = items[index];
            return RucListRow(
              title: notice.title,
              meta: l10n.noticeMeta(
                  notice.org, formatMoment(l10n, notice.publishedAt)),
              badge: notice.pinned ? l10n.noticePinned : null,
              marked: !notice.read,
              onTap: () => openNotice(context, notice),
            );
          }
          if (pending != null) {
            return RucAsync(
              value: pending,
              onRetry: () =>
                  ref.invalidate(noticePageProvider((pendingPage, _query))),
              data: (_) => const SizedBox.shrink(),
            );
          }
          if (items.length >= first.total) {
            return Padding(
              padding: const EdgeInsets.all(Gap.l),
              child: Text(l10n.noticesAllLoaded(first.total),
                  style: context.type.rowMeta, textAlign: TextAlign.center),
            );
          }
          // 还有下一页，但滚动还没触发取数。占位而不是放按钮：下一页是自动来的。
          return RucMessage.loading();
        },
      ),
    );
  }
}
