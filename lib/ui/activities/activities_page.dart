import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activities_repository.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';
import '../failure.dart';
import 'activity_filter_sheet.dart';
import 'activity_page.dart';
import 'activity_search_page.dart';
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

/// 学务中心的活动。主角是下一场报了名的活动；下面是形势与政策讲座、研讨各自的
/// 积分（毕业要求分别计）；再下面是还没结束的全部活动，从近到远，按类别胶囊与
/// 筛选面板筛。按名称搜（含往期）在顶栏。
class ActivitiesPage extends ConsumerStatefulWidget {
  const ActivitiesPage({super.key});

  @override
  ConsumerState<ActivitiesPage> createState() => _ActivitiesPageState();
}

/// 类别胶囊里形势与政策的两类排在最前：学生来这里最常找的就是它们。
const _lecture = ActivityKind(3, ActivityType.currentAffairsLecture);
const _seminar = ActivityKind(3, ActivityType.currentAffairsSeminar);

class _ActivitiesPageState extends ConsumerState<ActivitiesPage> {
  /// 往期第二页起往后取到的，按类别分开存；第一页在 provider 里。
  final _morePast = <ActivityKind?, List<ActivitySummary>>{};
  bool _loadingPast = false;

  /// 最近一次显示的「下一个活动」。没有了以后大卡收起，收起的途中还画它。
  JoinedActivity? _next;

  Future<void> _loadMorePast(ActivityKind? kind, int loaded) async {
    setState(() => _loadingPast = true);
    final page = loaded ~/ ActivitiesRepository.pageSize + 1;
    final result = await AsyncValue.guard(() => ref.read(activitiesRepositoryProvider).browse(kind: kind, page: page));
    if (!mounted) return;
    setState(() => _loadingPast = false);
    switch (result) {
      case AsyncData(:final value):
        setState(() => (_morePast[kind] ??= []).addAll(value.activities));
      case AsyncError(:final error):
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context).showRucSnackBar(l10n.loadMoreFailed(errorReason(l10n, error)));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _openFilters() async {
    final filter = ref.read(activityFilterProvider);
    final next = await editActivityFilters(context, filter: filter);
    // 划走面板返回 null，那是「没改」。
    if (next == null || !mounted) return;
    await ref.read(activityFilterProvider.notifier).set(next);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    final filter = ref.watch(activityFilterProvider);
    final joined = ref.watch(joinedActivitiesProvider);
    final coming = [
      for (final a in joined.value ?? const <JoinedActivity>[])
        if (a.end.isAfter(now)) a,
    ]..sort((a, b) => a.begin.compareTo(b.begin));
    if (coming.isNotEmpty) _next = coming.first;
    final breakdown = ref.watch(scoreBreakdownProvider);
    final upcoming = ref.watch(upcomingActivitiesProvider);

    return Scaffold(
      body: RucPage(
        title: l10n.featureActivities,
        actions: [
          RucBarAction(
            icon: Icons.event_available_outlined,
            tooltip: l10n.activitiesJoinedTitle,
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const JoinedActivitiesPage())),
          ),
          RucBarAction(
            icon: Icons.search,
            tooltip: l10n.activitiesSearch,
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ActivitySearchPage())),
          ),
          RucBarAction(
            icon: Icons.tune,
            tooltip: l10n.filterTitle,
            badge: filter.hasSheetFilters,
            onPressed: _openFilters,
          ),
        ],
        onRefresh: () async {
          _morePast.clear();
          ref
            ..invalidate(joinedActivitiesProvider)
            ..invalidate(scoreBreakdownProvider)
            ..invalidate(activityHistoryProvider)
            ..invalidate(upcomingActivitiesProvider);
          await ref.read(upcomingActivitiesProvider.future).then((_) {}, onError: (Object _) {});
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        // 类别胶囊不吸顶：吸顶行只能排在全部正文之前，而这一页先要放大卡与磁贴。
        // 往下翻了要换条件时，顶栏的筛选按钮一直在。
        children: [
          // 这一页的主角：下一个要去的活动（深色大卡）。没有就不占位置；取到以后展开，
          // 不是一下子插在最上面、把下面整页顶下去。
          RucExpand(
            open: coming.isNotEmpty,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(bottom: Gap.m),
              child: _NextActivity(activity: _next!, count: coming.length),
            ),
          ),
          // 形势与政策讲座、研讨各自的积分：毕业要求两类分别够数。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Row(
              spacing: Gap.m,
              children: [
                for (final (kind, label) in [
                  (_lecture, l10n.activitiesLecturePoints),
                  (_seminar, l10n.activitiesSeminarPoints),
                ])
                  Expanded(
                    child: _FigureTile(
                      label: label,
                      figure: breakdown.value?.pointsOf(kind),
                      failed: breakdown.hasError,
                      unit: l10n.activitiesScoreUnit,
                      onTap: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ScoresPage())),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: Gap.l),
          _KindChips(upcoming: upcoming.value, filter: filter),
          RucAsync(
            value: upcoming,
            onRetry: () => ref.invalidate(upcomingActivitiesProvider),
            data: (all) {
              final shown = [for (final a in all) if (filter.admits(a)) a];
              // 换了筛选是另一份清单，整块交替。
              return RucSwitcher(
                child: Column(
                  key: ValueKey(
                      (filter.kind, filter.campus, filter.seatsLeftOnly, filter.pointsOnly, filter.includeEnded)),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (shown.isEmpty)
                      all.isEmpty ? RucMessage(text: l10n.activitiesEmpty) : _filteredEmpty()
                    else
                      for (final a in shown) _card(a, now, joined: coming.any((j) => j.id == a.id)),
                    if (filter.includeEnded) _past(filter, now),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// 全被条件筛掉了：就地给「重置」，不用再去筛选面板里找是哪一项。
  Widget _filteredEmpty() {
    final l10n = L10n.of(context);
    return RucMessage(
      text: l10n.activitiesFilteredEmpty,
      actionLabel: l10n.filterClear,
      onAction: () => ref.read(activityFilterProvider.notifier).set(const ActivityFilter()),
    );
  }

  Widget _card(ActivitySummary a, DateTime now, {bool joined = false}) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
        child: ActivityCard(
          id: a.id,
          name: a.name,
          begin: a.begin,
          end: a.end,
          location: a.location,
          poster: a.poster,
          now: now,
          // 报了名的不标「已满」：自己已经占着一个名额。
          seats: a.seats == Seats.full && joined ? null : a.seats,
          points: a.points,
        ),
      );

  /// 往期：接在没结束的后面，按类别交给学校筛（往期太多，没法全取回来），其余
  /// 条件在本地筛。学校的列表把没结束的也排在前头，这里去掉，上面已经列过。
  Widget _past(ActivityFilter filter, DateTime now) {
    final l10n = L10n.of(context);
    final kind = filter.kind;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
          child: Text(l10n.activitiesEnded, style: context.type.label),
        ),
        // 结束了的活动报名也早结束了，「只看名额未满的」时往期一条也不会有，不去取，
        // 免得「加载更多」怎么点都是空的。
        if (filter.seatsLeftOnly)
          RucMessage(text: l10n.activitiesFilteredEmpty)
        else
          RucAsync(
            value: ref.watch(activityHistoryProvider(kind)),
            onRetry: () => ref.invalidate(activityHistoryProvider(kind)),
            data: (first) {
              final fetched = [...first.activities, ...?_morePast[kind]];
              final shown = [
                for (final a in fetched)
                  if (!a.end.isAfter(now) && filter.admits(a)) a,
              ];
              return RucLoadMore(
                key: ValueKey(kind),
                hasMore: fetched.length < first.total,
                busy: _loadingPast,
                label: l10n.activitiesLoadMore,
                onLoadMore: () => _loadMorePast(kind, fetched.length),
                children: [for (final a in shown) _card(a, now)],
              );
            },
          ),
      ],
    );
  }
}

/// 一排类别胶囊。只列眼下真有活动的类别，带条数，点进去不会是空的；
/// 条数按面板里的条件算过，与点进去看到的一致。
class _KindChips extends ConsumerWidget {
  const _KindChips({required this.upcoming, required this.filter});

  final List<ActivitySummary>? upcoming;
  final ActivityFilter filter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final names = ref.watch(activityTypeNamesProvider);
    final counts = <ActivityKind, int>{};
    var all = 0;
    for (final a in upcoming ?? const <ActivitySummary>[]) {
      if (!filter.admitsIgnoringKind(a)) continue;
      all++;
      counts.update(a.type.kind, (n) => n + 1, ifAbsent: () => 1);
    }
    // 选中的那一类即便眼下筛没了也留着，不然取消不了。
    if (filter.kind case final ActivityKind kind) {
      counts.putIfAbsent(kind, () => 0);
    }
    final kinds = counts.keys.toList()
      ..sort((a, b) {
        int rank(ActivityKind k) => k == _lecture ? 0 : k == _seminar ? 1 : 2;
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : counts[b]!.compareTo(counts[a]!);
      });

    void choose(ActivityKind? kind) =>
        ref.read(activityFilterProvider.notifier).set(filter.copyWith(kind: () => kind));

    String label(String name, int count) => upcoming == null ? name : l10n.activitiesKindCount(name, count);

    return SizedBox(
      height: 44 + Gap.m,
      // 类别与条数是取到以后才有的：整排淡入，不一个个冒出来。
      child: RucSwitcher(
        child: ListView(
          key: ValueKey((names.hasValue, names.hasError, upcoming == null)),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
          children: [
            RucChip(label: label(l10n.filterAll, all), selected: filter.kind == null, onPressed: () => choose(null)),
            // 类别名没取到时只剩「全部」，出错在胶囊里说明，点一下重取。
            ...switch (names) {
              AsyncValue(:final Map<ActivityKind, String> value) => [
                  for (final kind in kinds) ...[
                    const SizedBox(width: Gap.s),
                    RucChip(
                      key: ValueKey(kind),
                      label: label(
                        value[kind] ?? (throw StateError('类别 $kind 不在学校给的类别表里')),
                        counts[kind]!,
                      ),
                      selected: filter.kind == kind,
                      onPressed: () => choose(kind),
                    ),
                  ],
                ],
              AsyncValue(hasError: true) => [
                  const SizedBox(width: Gap.s),
                  RucChip(
                    label: l10n.activitiesKindsFailed,
                    selected: false,
                    onPressed: () => ref.invalidate(activityTypeNamesProvider),
                  ),
                ],
              _ => const <Widget>[],
            },
          ],
        ),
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
                child: RucSwitcher(
                  alignment: Alignment.topLeft,
                  child: failed && figure == null
                      ? Align(
                          alignment: Alignment.bottomLeft,
                          child: Text(L10n.of(context).stateFailed, style: t.body.copyWith(color: c.textSecondary)),
                        )
                      : RucRollingNumber(value: figure, style: t.figureL, unit: unit, unitStyle: t.unit),
                ),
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
    this.seats,
    this.points,
  });

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;
  final Uri? poster;
  final DateTime now;

  /// 名额状态；「我参加的」里不给。
  final Seats? seats;

  /// 参与分；不给分的为 null。
  final int? points;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final locale = Localizations.localeOf(context).toString();
    final ended = !end.isAfter(now);
    final sameDay = begin.year == end.year && begin.month == end.month && begin.day == end.day;
    String meta(PluginItem<ActivityProps> item) => [
      sameDay
          ? DateFormat.Hm(locale).format(begin)
          : '${DateFormat.Hm(locale).format(begin)} – ${DateFormat.MMMd(locale).format(end)}',
      if (item.text('location', location) case final where when where.isNotEmpty) where,
    ].join(' · ');
    final l10n = L10n.of(context);
    // 结束了的活动名额已经没有意义，不标。
    final seatsText = ended
        ? null
        : switch (seats) {
            Seats.left => (l10n.activitySeatsLeft, c.positive),
            Seats.full => (l10n.activitySeatsFull, c.textTertiary),
            null => null,
          };
    Widget card(PluginItem<ActivityProps> item) => Opacity(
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
                      // 往期（搜索、含已结束）会翻到往年，那时第三行写年份而不是星期。
                      Text(
                        begin.year == now.year ? DateFormat.E(locale).format(begin) : DateFormat.y(locale).format(begin),
                        style: t.rowMeta,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      item.withAfterTitle(
                        Text(
                          item.text('name', name),
                          style: item.title(t.rowTitle),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: Gap.xs),
                      Text(meta(item), style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (seatsText != null || points != null) ...[
                        const SizedBox(height: Gap.s),
                        Row(
                          spacing: Gap.s,
                          children: [
                            if (seatsText case (final String label, final Color color))
                              Text(label, style: t.rowMeta.copyWith(color: color, fontWeight: FontWeight.w500)),
                            if (points case final int points)
                              Text(l10n.activityPoints(points), style: t.rowMeta.copyWith(color: c.textPrimary)),
                          ],
                        ),
                      ],
                      item.belowInfo(),
                    ],
                  ),
                ),
                if (poster case final Uri image) ...[
                  const SizedBox(width: Gap.m),
                  ClipPath(
                    clipper: ShapeBorderClipper(shape: rucShape(Radii.inner)),
                    child: RucNetworkImage(
                      image,
                      width: 56,
                      height: 74,
                      fit: BoxFit.cover,
                      cacheWidth: 168,
                      placeholder: ColoredBox(color: c.surfaceMuted),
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
    return PluginWrap.item(
      point: activityItem,
      data: (id: id, name: name, begin: begin, end: end, location: location),
      onOpen: () => _open(context, id, name),
      builder: (_, item) => card(item),
    );
  }
}

/// 下一个要去的活动：开始时刻用大号数字，下面是名字与日期地点。
class _NextActivity extends StatelessWidget {
  const _NextActivity({required this.activity, required this.count});

  final JoinedActivity activity;

  /// 报了名、还没结束的一共几场（含这一场）。
  final int count;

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
            // 取消了这一场，换成再下一场：深色底不动，里面的字交替。
            child: RucSwitcher(
              resize: true,
              alignment: Alignment.topLeft,
              child: Column(
                key: ValueKey((a.id, count > 1)),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    count > 1
                        ? l10n.activitiesNextOf(DateFormat.MMMEd(locale).format(a.begin), count)
                        : l10n.activitiesNext(DateFormat.MMMEd(locale).format(a.begin)),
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
      ),
    );
  }
}
