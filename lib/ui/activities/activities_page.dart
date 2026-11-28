import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activities_repository.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';
import 'activity_page.dart';
import 'scores_page.dart';

/// 活动的起止，写成一行：同一天的「12月2日 19:00–20:30」，跨天的
/// 「11月29日 14:00 – 12月9日 17:00」。不在今年的带年份。
String activitySpan(BuildContext context, DateTime begin, DateTime end) {
  final locale = Localizations.localeOf(context).toString();
  final now = DateTime.now();
  String day(DateTime d) =>
      (d.year == now.year ? DateFormat.MMMd(locale) : DateFormat.yMMMd(locale)).format(d);
  final hm = DateFormat.Hm(locale);
  final sameDay = begin.year == end.year && begin.month == end.month && begin.day == end.day;
  return sameDay
      ? '${day(begin)} ${hm.format(begin)}–${hm.format(end)}'
      : '${day(begin)} ${hm.format(begin)} – ${day(end)} ${hm.format(end)}';
}

void _open(BuildContext context, int id, String name) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => ActivityPage(id: id, name: name)));

/// 学务中心的活动：即将参加的、积分，下面按「最新／即将开始／热门」翻全校的活动。
class ActivitiesPage extends ConsumerStatefulWidget {
  const ActivitiesPage({super.key});

  @override
  ConsumerState<ActivitiesPage> createState() => _ActivitiesPageState();
}

class _ActivitiesPageState extends ConsumerState<ActivitiesPage> {
  ActivityFeed _feed = ActivityFeed.latest;

  /// 第二页起往后取到的，按排法分开存；第一页在 provider 里。
  final _more = <ActivityFeed, List<ActivitySummary>>{};
  bool _loadingMore = false;

  Future<void> _loadMore(int loaded) async {
    setState(() => _loadingMore = true);
    final feed = _feed;
    final page = loaded ~/ ActivitiesRepository.pageSize + 1;
    final result = await AsyncValue.guard(() => ref.read(activitiesRepositoryProvider).activities(feed, page: page));
    if (!mounted) return;
    setState(() => _loadingMore = false);
    switch (result) {
      case AsyncData(:final value):
        setState(() => (_more[feed] ??= []).addAll(value.activities));
      case AsyncError(:final error):
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final now = DateTime.now();
    final upcoming = [
      for (final a in ref.watch(joinedActivitiesProvider).value ?? const <JoinedActivity>[])
        if (a.end.isAfter(now)) a,
    ]..sort((a, b) => a.begin.compareTo(b.begin));
    final scores = ref.watch(activityScoresProvider).value;
    final total = scores?.fold<int>(0, (sum, c) => sum + c.score);

    return Scaffold(
      body: RucPage(
        title: l10n.featureActivities,
        onRefresh: () async {
          _more.clear();
          ref
            ..invalidate(joinedActivitiesProvider)
            ..invalidate(activityScoresProvider)
            ..invalidate(activitiesProvider);
          await ref.read(activitiesProvider(_feed).future);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 这一页的主角：下一个要去的活动。其余报了名的排在它下面。
          if (upcoming.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
              child: Text(l10n.activitiesJoined, style: t.label),
            ),
            _NextActivity(activity: upcoming.first),
            for (final (i, a) in upcoming.skip(1).indexed)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? Gap.s : 0),
                child: RucGroupedItem(
                  first: i == 0,
                  last: i == upcoming.length - 2,
                  child: RucListRow(
                    title: a.name,
                    meta: [activitySpan(context, a.begin, a.end), if (a.location.isNotEmpty) a.location].join(' · '),
                    onTap: () => _open(context, a.id, a.name),
                  ),
                ),
              ),
            const SizedBox(height: Gap.l),
          ],
          RucGroupedItem(
            first: true,
            last: true,
            child: InkWell(
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => const ScoresPage())),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                child: Row(
                  children: [
                    Expanded(child: Text(l10n.activitiesScore, style: t.rowTitle)),
                    if (total != null) Text(l10n.activitiesScoreValue(total), style: t.rowMeta),
                    const SizedBox(width: Gap.xs),
                    Icon(Icons.chevron_right, size: 18, color: context.colors.textTertiary),
                  ],
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, Gap.m),
            child: Row(
              spacing: Gap.s,
              children: [
                for (final (feed, label) in [
                  (ActivityFeed.latest, l10n.activitiesLatest),
                  (ActivityFeed.upcoming, l10n.activitiesUpcoming),
                  (ActivityFeed.popular, l10n.activitiesPopular),
                ])
                  RucChip(label: label, selected: _feed == feed, onPressed: () => setState(() => _feed = feed)),
              ],
            ),
          ),
          RucAsync(
            value: ref.watch(activitiesProvider(_feed)),
            onRetry: () => ref.invalidate(activitiesProvider(_feed)),
            data: (first) {
              final all = [...first.activities, ...?_more[_feed]];
              if (all.isEmpty) return RucMessage(text: l10n.activitiesEmpty);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, a) in all.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == all.length - 1,
                      child: RucListRow(
                        title: a.name,
                        meta: [activitySpan(context, a.begin, a.end), if (a.location.isNotEmpty) a.location].join(' · '),
                        onTap: () => _open(context, a.id, a.name),
                      ),
                    ),
                  if (all.length < first.total)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
                      child: RucButton(
                        label: l10n.activitiesLoadMore,
                        busy: _loadingMore,
                        onPressed: _loadingMore ? null : () => _loadMore(all.length),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 下一个要去的活动：开始时刻用大号数字，下面是名字与日期地点。
class _NextActivity extends StatelessWidget {
  const _NextActivity({required this.activity});

  final JoinedActivity activity;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final locale = Localizations.localeOf(context).toString();
    final a = activity;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context, a.id, a.name),
          child: Padding(
            padding: const EdgeInsets.all(Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(DateFormat.Hm(locale).format(a.begin), style: t.figureL),
                const SizedBox(height: Gap.s),
                Text(a.name, style: t.heading, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: Gap.xs),
                Text(
                  [activitySpan(context, a.begin, a.end), if (a.location.isNotEmpty) a.location].join(' · '),
                  style: t.rowMeta,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
