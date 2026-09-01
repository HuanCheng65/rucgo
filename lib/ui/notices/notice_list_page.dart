import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/notice.dart';
import '../app_context.dart';
import '../format.dart';
import '../web_page.dart';
import 'notice_filter_sheet.dart';
import 'open_notice.dart';

/// 通知公告的完整列表，带筛选。
///
/// 两万多条，只能翻页取。快划到底部前一屏就自动取下一页；[_busy] 保证同一时刻
/// 只有一个请求在飞，[_moreError] 非空时停止自动触发，改为让用户按重试——否则
/// 一旦服务端出问题，滚到底就会变成不停地重发同一个失败请求。
class NoticeListPage extends StatefulWidget {
  const NoticeListPage({super.key, required this.app});

  final AppContext app;

  @override
  State<NoticeListPage> createState() => _NoticeListPageState();
}

class _NoticeListPageState extends State<NoticeListPage> {
  static const _pageSize = 20;

  /// 分类与部门清单。取不到不影响看列表，只是筛不了，所以与列表分开加载。
  Loadable<NoticeFilters> _filters = const Loading();

  /// 首屏。它同时承载「需要登录」与「出错」两种状态。
  Loadable<NoticePage> _first = const Loading();

  /// 首屏之后翻出来的。
  final _more = <Notice>[];

  NoticeQuery _query = const NoticeQuery();
  final _keyword = TextEditingController();

  bool _busy = false;

  /// 翻页失败与首屏失败要分开：首屏失败整页无内容，翻页失败上面的内容还在，
  /// 只该在底部提示一句。
  Object? _moreError;

  @override
  void initState() {
    super.initState();
    _loadFilters();
    _loadFirst();
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _loadFilters() async {
    final result = await loadInto(widget.app.portal.noticeFilters);
    if (mounted) setState(() => _filters = result);
  }

  Future<void> _loadFirst() async {
    setState(() {
      _first = const Loading();
      _more.clear();
      _moreError = null;
    });
    final result = await loadInto(() =>
        widget.app.portal.notices(page: 1, rows: _pageSize, query: _query));
    if (mounted) setState(() => _first = result);
  }

  /// 换筛选条件就是换一份列表，已经翻出来的几页必须丢掉重来。
  void _apply(NoticeQuery query) {
    setState(() => _query = query);
    _loadFirst();
  }

  Future<void> _loadMore(NoticePage first) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _moreError = null;
    });

    final loaded = first.items.length + _more.length;
    final result = await loadInto(() => widget.app.portal.notices(
        page: loaded ~/ _pageSize + 1, rows: _pageSize, query: _query));
    if (!mounted) return;

    setState(() {
      _busy = false;
      switch (result) {
        case Ready(value: final page):
          _more.addAll(page.items);
        case Failed(error: final error):
          _moreError = error;
        case NeedsLogin():
          // 翻到一半凭据失效，整页退回登录提示——继续显示半页旧内容只会让人以为
          // 后面没有了。
          _first = result;
        case Loading():
          break;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.cardNotices),
        actions: [
          // 清单没取到就筛不了，此时不摆一个点了没反应的图标。
          if (_filters case Ready(value: final filters))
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
            _header(context),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            Expanded(
              child: switch (_first) {
                Loading() => RucMessage.loading(),
                NeedsLogin(system: final system) => RucMessage(
                    text: l10n.stateNeedsLogin(system.provider.label(l10n)),
                    actionLabel: l10n.actionLogin,
                    onAction: () => _signIn(system),
                  ),
                Failed(error: final error) => RucMessage(
                    text: l10n.stateFailed,
                    detail: '$error',
                    actionLabel: l10n.actionRetry,
                    onAction: _loadFirst,
                  ),
                Ready(value: final first) when first.items.isEmpty =>
                  RucMessage(text: l10n.noticesEmpty),
                Ready(value: final first) => _list(context, first),
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _loadFilters();
      await _loadFirst();
    }
  }

  Widget _header(BuildContext context) {
    final l10n = L10n.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
          child: RucSearchField(
            controller: _keyword,
            hint: l10n.noticeSearchHint,
            onSubmitted: (value) => _apply(_query.withKeyword(value.trim())),
          ),
        ),
        // 清单取不到就只剩搜索，不摆一排点不动的空胶囊。
        if (_filters case Ready(value: final filters))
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
    final items = [...first.items, ..._more];
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        // 提前一屏开始取，让下一页在滑到底之前就到位。
        if (notification.metrics.extentAfter < 800 &&
            _moreError == null &&
            items.length < first.total) {
          _loadMore(first);
        }
        // 不拦截通知，滚动条一类的东西还要用它。
        return false;
      },
      child: _rows(context, l10n, first, items),
    );
  }

  Widget _rows(BuildContext context, L10n l10n, NoticePage first,
      List<Notice> items) {
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      itemCount: items.length + 1,
      separatorBuilder: (_, _) => Divider(
          color: context.colors.border,
          height: 0.5,
          thickness: 0.5,
          indent: Gap.l,
          endIndent: Gap.l),
      itemBuilder: (context, index) {
        if (index == items.length) return _footer(context, first, items.length);
        final notice = items[index];
        return RucListRow(
          title: notice.title,
          meta: l10n.noticeMeta(
              notice.org, formatMoment(l10n, notice.publishedAt)),
          badge: notice.pinned ? l10n.noticePinned : null,
          marked: !notice.read,
          onTap: () => openNotice(context, widget.app, notice),
        );
      },
    );
  }

  Widget _footer(BuildContext context, NoticePage first, int loaded) {
    final l10n = L10n.of(context);
    if (_busy) return RucMessage.loading();
    if (_moreError != null) {
      return RucMessage(
        text: l10n.stateFailed,
        detail: '$_moreError',
        actionLabel: l10n.actionRetry,
        onAction: () => _loadMore(first),
      );
    }
    if (loaded >= first.total) {
      return Padding(
        padding: const EdgeInsets.all(Gap.l),
        child: Text(l10n.noticesAllLoaded(first.total),
            style: context.type.rowMeta, textAlign: TextAlign.center),
      );
    }
    // 还有下一页，但滚动还没触发取数。占位而不是放按钮：下一页是自动来的。
    return RucMessage.loading();
  }
}
