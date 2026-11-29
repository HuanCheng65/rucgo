import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activities_repository.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';
import '../failure.dart';
import 'activity_page.dart';
import 'joined_page.dart';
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
  ActivityFeed _feed = ActivityFeed.upcoming;

  /// 第二页起往后取到的，按排法分开存；第一页在 provider 里。
  final _more = <ActivityFeed, List<ActivitySummary>>{};
  bool _loadingMore = false;

  /// 最近一次显示的「下一个活动」。没有了以后大卡收起，收起的途中还画它。
  JoinedActivity? _next;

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
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.loadMoreFailed(errorReason(l10n, error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    final upcoming = [
      for (final a in ref.watch(joinedActivitiesProvider).value ?? const <JoinedActivity>[])
        if (a.end.isAfter(now)) a,
    ]..sort((a, b) => a.begin.compareTo(b.begin));
    if (upcoming.isNotEmpty) _next = upcoming.first;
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
          // 这一页的主角：下一个要去的活动（深色大卡）。没有就不占位置；取到以后展开，
          // 不是一下子插在最上面、把下面整页顶下去。
          RucExpand(
            open: upcoming.isNotEmpty,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(bottom: Gap.m),
              child: _NextActivity(activity: _next!),
            ),
          ),
          // 两块数字磁贴：积分、报了名还没去的场数。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Row(
              spacing: Gap.m,
              children: [
                Expanded(
                  child: _FigureTile(
                    label: l10n.activitiesScore,
                    figure: total,
                    failed: ref.watch(activityScoresProvider).hasError,
                    unit: l10n.activitiesScoreUnit,
                    onTap: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => const ScoresPage())),
                  ),
                ),
                Expanded(
                  child: _FigureTile(
                    label: l10n.activitiesJoined,
                    figure: ref.watch(joinedActivitiesProvider).hasValue ? upcoming.length : null,
                    failed: ref.watch(joinedActivitiesProvider).hasError,
                    unit: l10n.activitiesJoinedUnit,
                    onTap: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => const JoinedActivitiesPage())),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, Gap.m),
            child: Row(
              spacing: Gap.s,
              children: [
                for (final (feed, label) in [
                  (ActivityFeed.upcoming, l10n.activitiesUpcoming),
                  (ActivityFeed.latest, l10n.activitiesLatest),
                  (ActivityFeed.popular, l10n.activitiesPopular),
                ])
                  RucChip(label: label, selected: _feed == feed, onPressed: () => setState(() => _feed = feed)),
              ],
            ),
          ),
          RucAsync(
            value: ref.watch(activitiesProvider(_feed)),
            onRetry: () => ref.invalidate(activitiesProvider(_feed)),
            // 换排法时新的一份从加载中开始。占位至少一屏高：列表一下子收成一小块，页面
            // 骤然变矮，滚动位置被截断，整页往上跳。
            loading: ConstrainedBox(
              constraints: BoxConstraints(minHeight: MediaQuery.sizeOf(context).height),
              child: Align(alignment: Alignment.topCenter, child: RucMessage.loading()),
            ),
            data: (first) {
              final all = [...first.activities, ...?_more[_feed]];
              if (all.isEmpty) return RucMessage(text: l10n.activitiesEmpty);
              return RucLoadMore(
                key: ValueKey(_feed),
                hasMore: all.length < first.total,
                busy: _loadingMore,
                label: l10n.activitiesLoadMore,
                onLoadMore: () => _loadMore(all.length),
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

/// 一块数字磁贴：上面是名字，下面是大号数字加单位。数字没到时只留名字；没取到
/// 就说没取到，点进去的那一页有原因和重试。
class _FigureTile extends StatelessWidget {
  const _FigureTile({
    required this.label,
    required this.figure,
    required this.failed,
    required this.unit,
    required this.onTap,
  });

  final String label;
  final int? figure;
  final bool failed;
  final String unit;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return Material(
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
              Text(label, style: t.label),
              const SizedBox(height: Gap.s),
              SizedBox(
                height: 40,
                child: failed && figure == null
                    ? Align(
                        alignment: Alignment.bottomLeft,
                        child: Text(L10n.of(context).stateFailed, style: t.body.copyWith(color: c.textSecondary)),
                      )
                    : RucRollingNumber(value: figure, style: t.figureL, unit: unit, unitStyle: t.unit),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个活动一张卡：左边大号日期，中间名字与时刻地点，右边海报缩略图。
/// 已经结束的整张淡一档：仍可点开看，但不和能参加的争视线。
class ActivityCard extends StatelessWidget {
  const ActivityCard({
    super.key,
    required this.id,
    required this.name,
    required this.begin,
    required this.end,
    required this.location,
    required this.poster,
    required this.now,
  });

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;
  final Uri? poster;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final locale = Localizations.localeOf(context).toString();
    final ended = !end.isAfter(now);
    final sameDay = begin.year == end.year && begin.month == end.month && begin.day == end.day;
    final meta = [
      sameDay
          ? DateFormat.Hm(locale).format(begin)
          : '${DateFormat.Hm(locale).format(begin)} – ${DateFormat.MMMd(locale).format(end)}',
      if (location.isNotEmpty) location,
    ].join(' · ');
    return Opacity(
      opacity: ended ? 0.55 : 1,
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context, id, name),
          child: Padding(
            padding: const EdgeInsets.all(Gap.m + 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 52,
                  child: Column(
                    children: [
                      Text(DateFormat('dd', locale).format(begin), style: t.figureM.copyWith(fontSize: 28)),
                      const SizedBox(height: 2),
                      Text(DateFormat.MMM(locale).format(begin), style: t.rowMeta),
                      Text(DateFormat.E(locale).format(begin), style: t.rowMeta),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: Gap.xs),
                      Text(meta, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                if (poster case final Uri image) ...[
                  const SizedBox(width: Gap.m),
                  ClipPath(
                    clipper: ShapeBorderClipper(shape: rucShape(Radii.inner)),
                    child: Image.network(
                      image.toString(),
                      width: 56,
                      height: 74,
                      fit: BoxFit.cover,
                      cacheWidth: 168,
                      errorBuilder: (_, _, _) => Container(width: 56, height: 74, color: c.surfaceMuted),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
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
    final l10n = L10n.of(context);
    final t = context.type;
    // 反色整块：这一页只有它这么重。
    final ink = context.colors.inverse;
    final locale = Localizations.localeOf(context).toString();
    final a = activity;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Material(
        color: ink.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context, a.id, a.name),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.xl, Gap.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.activitiesNext(DateFormat.MMMEd(locale).format(a.begin)),
                  style: t.label.copyWith(color: ink.textSecondary),
                ),
                const SizedBox(height: Gap.s),
                Text(DateFormat.Hm(locale).format(a.begin), style: t.figureXL.copyWith(color: ink.textPrimary)),
                const SizedBox(height: Gap.s),
                Text(a.name,
                    style: t.heading.copyWith(color: ink.textPrimary), maxLines: 2, overflow: TextOverflow.ellipsis),
                if (a.location.isNotEmpty) ...[
                  const SizedBox(height: Gap.xs),
                  Text(a.location, style: t.rowMeta.copyWith(color: ink.textSecondary)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
