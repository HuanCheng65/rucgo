import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../net/http_client.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/news.dart';
import '../../systems/news/news.dart';
import '../async_view.dart';
import '../failure.dart';
import '../browser/browser.dart';
import 'news_sources_page.dart';

/// 资讯订阅：订阅的各个来源合成一条按日期排的信息流。
///
/// 主角是信息流本身。顶上一排胶囊按来源筛选；管理订阅收在右上角。点开一条就是
/// 原文网页，本应用不另取正文。
class NewsFeedPage extends ConsumerStatefulWidget {
  const NewsFeedPage({super.key});

  @override
  ConsumerState<NewsFeedPage> createState() => _NewsFeedPageState();
}

class _NewsFeedPageState extends ConsumerState<NewsFeedPage> {
  /// 只看这一个来源（[NewsSource.key]）。null 是全部。
  String? _only;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final subscriptions = ref.watch(newsSubscriptionsProvider);
    final feed = ref.watch(newsFeedProvider);
    final read = ref.watch(newsReadProvider);
    final since = ref.watch(newsSinceProvider);
    final view = feed.view;

    // 筛的那个来源被退订了，回到全部。
    final only = subscriptions.any((s) => s.key == _only) ? _only : null;
    final items = only == null
        ? view.items
        : [for (final i in view.items) if (i.source == only) i];
    final labels = {for (final s in subscriptions) s.key: s.label};

    // 显示出来的不够一屏，而后面还有，就接着取：不能指望用户去滑一个滑不动的列表。
    if (items.length < 12 && view.next.isNotEmpty && feed.loading.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => ref.read(newsFeedProvider.notifier).loadMore());
    }

    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && notification.metrics.extentAfter < 800) {
            ref.read(newsFeedProvider.notifier).loadMore();
          }
          return false;
        },
        child: RucPage(
          title: l10n.newsTitle,
          onRefresh: subscriptions.isEmpty
              ? null
              : () => ref.read(newsFeedProvider.notifier).refresh(),
          actions: [
            RucBarAction(
              icon: Icons.add_rounded,
              tooltip: l10n.newsManage,
              onPressed: () => _manage(context),
            ),
          ],
          pinned: subscriptions.length < 2
              ? null
              : _chips(context, subscriptions, only),
          slivers: [
            RucSliverSwitcher(
              on: (subscriptions.isEmpty, only, items.isEmpty),
              slivers: [
                if (subscriptions.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: Gap.xxl),
                      child: RucMessage(
                        text: l10n.newsEmpty,
                        actionLabel: l10n.newsChooseSources,
                        onAction: () => _manage(context),
                      ),
                    ),
                  )
                else ...[
                  SliverToBoxAdapter(
                    child: RucMaybe(child: feed.failures.isEmpty ? null : _failures(context, feed, labels)),
                  ),
                  ..._days(context, items, labels, read, since),
                  SliverToBoxAdapter(child: _footer(context, feed)),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _manage(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const NewsSourcesPage()));

  Widget _chips(BuildContext context, List<NewsSource> subscriptions, String? only) {
    final l10n = L10n.of(context);
    return SizedBox(
      height: 44 + Gap.m,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
        children: [
          RucChip(
            label: l10n.filterAll,
            selected: only == null,
            onPressed: () => setState(() => _only = null),
          ),
          for (final s in subscriptions) ...[
            const SizedBox(width: Gap.s),
            RucChip(
              label: s.label,
              selected: only == s.key,
              onPressed: () => setState(() => _only = s.key),
            ),
          ],
        ],
      ),
    );
  }

  /// 按天分组：每一天一个小标题、一块白底。
  List<Widget> _days(
    BuildContext context,
    List<NewsItem> items,
    Map<String, String> labels,
    Set<String> read,
    DateTime? since,
  ) {
    final days = <DateTime, List<NewsItem>>{};
    for (final item in items) {
      (days[item.date] ??= []).add(item);
    }
    return [
      for (final MapEntry(key: day, value: dayItems) in days.entries) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(_dayLabel(L10n.of(context), day), style: context.type.label),
          ),
        ),
        SliverList.builder(
          itemCount: dayItems.length,
          itemBuilder: (context, index) {
            final item = dayItems[index];
            final unread = !read.contains(item.key);
            return RucGroupedItem(
              first: index == 0,
              last: index == dayItems.length - 1,
              child: PluginWrap.item(
                point: newsItem,
                data: (item: item, label: labels[item.source] ?? item.source, read: !unread),
                onOpen: () => _open(context, item),
                builder: (context, row) => RucListRow(
                  title: row.text('title', item.title),
                  titleStyle: row.title(context.type.rowTitle),
                  titleEnd: row.titleEnd(),
                  below: row.belowInfo(),
                  meta: _only == null && labels[item.source] != null ? row.text('label', labels[item.source]!) : null,
                  marked: unread && since != null && !item.date.isBefore(since),
                  trailing: item.cover == null ? null : _Cover(url: item.cover!),
                  onTap: () => _open(context, item),
                ),
              ),
            );
          },
        ),
      ],
    ];
  }

  Future<void> _open(BuildContext context, NewsItem item) async {
    final marking = ref.read(newsReadProvider.notifier).mark(item);
    await openInApp(context, item.url, item.title);
    await marking;
  }

  /// 取不到的来源。要登录的单独说，给登录按钮；别的给重试，并写明是哪几个。
  Widget _failures(
      BuildContext context, NewsFeedState feed, Map<String, String> labels) {
    final l10n = L10n.of(context);
    // 门户会话失效（公众号、新闻栏目），或校外时 WebVPN 网关要的 CAS 会话失效
    // （被网关拦的官网栏目）：都给登录按钮，登的是报错的那个系统。
    if (feed.failures.values.whereType<SessionExpired>().firstOrNull
        case SessionExpired(:final system)) {
      return RucNeedsLogin(system: system, onSignIn: () => signIn(context, ref, system));
    }
    final names = [
      for (final lane in feed.failures.keys)
        lane == wechatLane ? l10n.newsKindWechat : labels[lane] ?? lane,
    ];
    return RucMessage(
      icon: Icons.error_outline_rounded,
      text: l10n.newsFailed(names.length),
      detail: names.join('、'),
      actionLabel: l10n.actionRetry,
      onAction: () => ref.read(newsFeedProvider.notifier).retry(),
    );
  }

  Widget _footer(BuildContext context, NewsFeedState feed) {
    final view = feed.view;
    final idle = feed.loading.isEmpty;
    return RucSwitcher(
      child: view.complete && idle
          ? Padding(
              key: const ValueKey(#end),
              padding: const EdgeInsets.all(Gap.l),
              child: Text(L10n.of(context).newsAllLoaded,
                  style: context.type.rowMeta, textAlign: TextAlign.center),
            )
          : view.next.isEmpty && idle
              ? const SizedBox(key: ValueKey(#stopped), height: Gap.xxl)
              : KeyedSubtree(key: const ValueKey(#loading), child: RucMessage.loading()),
    );
  }

  static String _dayLabel(L10n l10n, DateTime day) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (today.difference(day).inDays) {
      0 => l10n.newsToday,
      1 => l10n.momentShortYesterday,
      _ when day.year == now.year => l10n.momentShortThisYear(day),
      _ => l10n.momentShortEarlier(day),
    };
  }
}

/// 推文封面。加载失败就不占位置——一张图都没有的行照样能读。
class _Cover extends StatelessWidget {
  const _Cover({required this.url});

  final Uri url;

  static const _size = 56.0;

  @override
  Widget build(BuildContext context) => ClipRSuperellipse(
        borderRadius: BorderRadius.circular(Radii.inner),
        child: RucNetworkImage(
          url,
          width: _size,
          height: _size,
          fit: BoxFit.cover,
          // 底色先淡掉再让出位置，不是一块灰忽然没了。
          errorBuilder: (context, _, _) => TweenAnimationBuilder<double>(
            tween: Tween(begin: 1, end: 0),
            duration: Motion.exit,
            curve: Motion.exitCurve,
            builder: (context, t, _) => t == 0
                ? const SizedBox.shrink()
                : Container(width: _size, height: _size, color: context.colors.surfaceMuted.withValues(alpha: t)),
          ),
          placeholder: ColoredBox(color: context.colors.surfaceMuted),
        ),
      );
}
