import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/near_end.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';
import '../failure.dart';
import 'activities_page.dart';

/// 按名称搜全部活动，含往期，从晚到早。搜索框吸顶，进来就弹出键盘。
class ActivitySearchPage extends ConsumerStatefulWidget {
  const ActivitySearchPage({super.key});

  @override
  ConsumerState<ActivitySearchPage> createState() => _ActivitySearchPageState();
}

class _ActivitySearchPageState extends ConsumerState<ActivitySearchPage> {
  final _keyword = TextEditingController();
  String _query = '';

  /// 第二页起往后取到的，按关键字分开存；第一页在 provider 里。
  /// 一项是一页：总数与实际条数对不上（活动中途下架）时，照取过几页、有没有取到空页来算，
  /// 照条数算会一直以为还有。
  final _more = <String, List<List<ActivitySummary>>>{};
  bool _loadingMore = false;

  /// 接着取下一页失败过：不再自动取，留着「加载更多」让人自己点。
  bool _moreFailed = false;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  /// [query] 是哪一份结果要的：换了词，正在淡出的那一份也可能刚好滚到底，它要的不取。
  Future<void> _loadMore(String query) async {
    if (query != _query) return;
    setState(() => _loadingMore = true);
    final page = 2 + (_more[query]?.length ?? 0);
    final result =
        await AsyncValue.guard(() => ref.read(activitiesRepositoryProvider).browse(query: query, page: page));
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      // 途中换了词，旧的那次失败不算到新的头上。
      if (query == _query) _moreFailed = result.hasError;
    });
    switch (result) {
      case AsyncData(:final value):
        setState(() => (_more[query] ??= []).add(value.activities));
      case AsyncError(:final error):
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context).showRucSnackBar(l10n.loadMoreFailed(errorReason(l10n, error)));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    return Scaffold(
      body: RucPage(
        title: l10n.activitiesSearch,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        pinned: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
          child: RucSearchField(
            controller: _keyword,
            hint: l10n.activitiesSearchHint,
            onSubmitted: (value) => setState(() {
              _query = value.trim();
              _moreFailed = false;
            }),
            onPage: true,
            autofocus: true,
          ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 没输入时不列全部两万多条：那不是搜索，是另一个列表。
          RucSwitcher(
            child: _query.isEmpty
                ? const SizedBox(width: double.infinity)
                : RucAsync(
                    key: ValueKey(_query),
                    value: ref.watch(activitySearchProvider(_query)),
                    onRetry: () => ref.invalidate(activitySearchProvider(_query)),
                    data: (first) {
                      final query = _query;
                      final more = _more[query] ?? const [];
                      final all = [...first.activities, for (final page in more) ...page];
                      final hasMore = all.length < first.total && (more.isEmpty || more.last.isNotEmpty);
                      if (all.isEmpty) return RucMessage(text: l10n.activitiesSearchEmpty);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
                            child: Text(l10n.activitiesSearchCount(first.total), style: context.type.label),
                          ),
                          RucNearEnd(
                            onReach: hasMore && !_loadingMore && !_moreFailed ? () => _loadMore(query) : null,
                            child: RucLoadMore(
                              hasMore: hasMore,
                              busy: _loadingMore,
                              label: l10n.activitiesLoadMore,
                              onLoadMore: () => _loadMore(query),
                              buttonPadding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
                              children: [
                                for (final a in all)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
                                    child: ActivityCard(
                                      id: a.id,
                                      name: a.name,
                                      begin: a.begin,
                                      end: a.end,
                                      location: a.location,
                                      poster: a.poster,
                                      now: now,
                                      seats: a.seats,
                                      points: a.points,
                                    ),
                                  ),
                              ],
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
