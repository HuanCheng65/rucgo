/// 学务中心（第二课堂）的状态：活动列表与筛选、详情与报名状态、我参与的、积分。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/activities/activities_repository.dart';
import '../systems/activities/activity.dart';
import 'dependencies.dart';
import 'snapshots.dart';
import 'sources.dart';
import 'plugged.dart';

ActivitiesRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(activitiesRepositoryProvider);
}

/// 还没结束的全部活动，从近到远。筛选都在本地做：通常只有一二十个，切条件是
/// 瞬间的；而且没填校区的活动交给学校筛会被筛掉（见 [ActivitiesRepository.upcoming]）。
final upcomingActivitiesProvider = FutureProvider.autoDispose<List<ActivitySummary>>(
  (ref) => ref.plugged(
    activitiesData,
    null,
    ref.source(Sources.upcomingActivities, () => _repo(ref).upcoming(), plugs: const [activitiesData]),
  ),
  name: Sources.upcomingActivities.name,
);

/// 类别的名字。学校改得极少。
final activityTypeNamesProvider = FutureProvider<Map<ActivityKind, String>>(
  (ref) => ref.source(Sources.activityTypeNames, () => _repo(ref).typeNames()),
  name: Sources.activityTypeNames.name,
);

final activityCampusesProvider = FutureProvider<List<Campus>>(
  (ref) => ref.source(Sources.activityCampuses, () => _repo(ref).campuses()),
  name: Sources.activityCampuses.name,
);

/// 按名称搜的第一页（含往期）。往后翻页由界面自己接着取。
final activitySearchProvider = FutureProvider.autoDispose.family<({int total, List<ActivitySummary> activities}), String>(
  (ref, query) => ref.source(Sources.activitySearch, () => _repo(ref).browse(query: query), argument: query),
  name: Sources.activitySearch.name,
);

/// 往期活动的第一页（含还没结束的，界面自己去掉），按当前选中的类别交给学校筛。
final activityHistoryProvider =
    FutureProvider.autoDispose.family<({int total, List<ActivitySummary> activities}), ActivityKind?>(
  (ref, kind) => ref.source(Sources.activityHistory, () => _repo(ref).browse(kind: kind), argument: kind),
  name: Sources.activityHistory.name,
);

final activityDetailProvider = FutureProvider.autoDispose.family<ActivityDetail, int>(
  (ref, id) => ref.plugged(
    activityDetailData,
    id,
    ref.source(Sources.activityDetail, () => _repo(ref).detail(id), argument: id, plugs: const [activityDetailData]),
  ),
  name: Sources.activityDetail.name,
);

/// 详情页按钮的状态。报名、取消之后作废重取。
final activityRegistrationProvider = FutureProvider.autoDispose.family<RegistrationState, int>(
  (ref, id) => ref.source(Sources.activityRegistration, () => _repo(ref).registration(id), argument: id),
  name: Sources.activityRegistration.name,
);

/// 自己参与过的全部活动，按开始时间从晚到早。
final joinedActivitiesProvider = FutureProvider<List<JoinedActivity>>((ref) => ref.plugged(joinedActivitiesData, null, ref.source(Sources.joinedActivities, () async {
  final all = await _repo(ref).joined();
  return all..sort((a, b) => b.begin.compareTo(a.begin));
}, plugs: const [joinedActivitiesData])), name: Sources.joinedActivities.name);

/// 一条积分记录与它归的那一类。
typedef KindedRecord = ({ScoreRecord record, ActivityKind kind});

/// 积分按 [ActivityKind] 分项，形势与政策因此分得出讲座与研讨。
class ScoreBreakdown {
  const ScoreBreakdown(this.records);

  /// 从晚到早。
  final List<KindedRecord> records;

  int get total => records.fold(0, (sum, r) => sum + r.record.score);

  int pointsOf(ActivityKind kind) =>
      records.where((r) => r.kind == kind).fold(0, (sum, r) => sum + r.record.score);

  /// 各类的分数与记录条数，分数高的在前。
  List<({ActivityKind kind, int points, int count})> get byKind {
    final groups = <ActivityKind, List<ScoreRecord>>{};
    for (final r in records) {
      (groups[r.kind] ??= []).add(r.record);
    }
    return [
      for (final MapEntry(:key, :value) in groups.entries)
        (kind: key, points: value.fold(0, (sum, r) => sum + r.score), count: value.length),
    ]..sort((a, b) => b.points.compareTo(a.points));
  }
}

/// 积分记录只标到小类（`atype`），讲座还是研讨要看活动本身的子类。活动的类别从
/// 「我参与的」里取；不在里面的（比如组织而非参加的活动）逐个查详情里的类别。
final scoreBreakdownProvider = FutureProvider.autoDispose<ScoreBreakdown>((ref) => ref.plugged(activityScoresData, null, ref.source(Sources.scoreBreakdown, () async {
  final repo = _repo(ref);
  final (records, joined) = await (repo.scoreRecords(), ref.watch(joinedActivitiesProvider.future)).wait;
  final types = {for (final a in joined) a.id: a.type};
  for (final id in {for (final r in records) r.activityId}.difference(types.keys.toSet())) {
    types[id] = await repo.activityType(id);
  }
  return ScoreBreakdown([
    for (final r in records..sort((a, b) => b.time.compareTo(a.time))) (record: r, kind: types[r.activityId]!.kind),
  ]);
}, snapshot: _scoresSnapshot, plugs: const [activityScoresData])), name: Sources.scoreBreakdown.name);

final _scoresSnapshot = SnapshotCodec<ScoreBreakdown>(
  encode: (s) => scoresCodec.encode(s.records),
  decode: (json) => ScoreBreakdown(scoresCodec.decode(json)),
);

/// 活动列表的筛选条件。
class ActivityFilter {
  const ActivityFilter({
    this.kind,
    this.campus,
    this.seatsLeftOnly = false,
    this.pointsOnly = false,
    this.includeEnded = false,
  });

  /// 类别胶囊选中的那一类；null 是全部。
  final ActivityKind? kind;

  /// 校区代码；null 是全部。**没填校区的活动总是留着**：学校里不少活动没填，按
  /// 校区筛掉它们，用户就看不到本校区的这些活动了。
  final String? campus;

  /// 只看名额未满的（[ActivitySummary.seats]）。本人能不能报仍以详情页为准。
  final bool seatsLeftOnly;

  /// 只看参加能拿积分的。
  final bool pointsOnly;

  /// 列表后面接着显示已结束的活动。
  final bool includeEnded;

  /// 面板里的几项是否有生效的，顶栏筛选按钮据此标红点。
  bool get hasSheetFilters => campus != null || seatsLeftOnly || pointsOnly || includeEnded;

  /// 除了类别以外的条件。类别胶囊上的条数按这个算：点哪个胶囊，看到的就是那么多。
  bool admitsIgnoringKind(ActivitySummary a) =>
      (campus == null || a.campus == null || a.campus == campus) &&
      (!seatsLeftOnly || a.seats == Seats.left) &&
      (!pointsOnly || a.awardsPoints);

  bool admits(ActivitySummary a) => (kind == null || a.type.kind == kind) && admitsIgnoringKind(a);

  ActivityFilter copyWith({
    ActivityKind? Function()? kind,
    String? Function()? campus,
    bool? seatsLeftOnly,
    bool? pointsOnly,
    bool? includeEnded,
  }) =>
      ActivityFilter(
        kind: kind == null ? this.kind : kind(),
        campus: campus == null ? this.campus : campus(),
        seatsLeftOnly: seatsLeftOnly ?? this.seatsLeftOnly,
        pointsOnly: pointsOnly ?? this.pointsOnly,
        includeEnded: includeEnded ?? this.includeEnded,
      );
}

/// 上次选的校区，下次打开照用。其余条件离开活动页就清掉。
const activityCampusKey = 'activities.campus';

class ActivityFilterNotifier extends Notifier<ActivityFilter> {
  @override
  ActivityFilter build() => ActivityFilter(campus: ref.watch(preferencesProvider).getString(activityCampusKey));

  Future<void> set(ActivityFilter next) async {
    final campusChanged = next.campus != state.campus;
    state = next;
    if (!campusChanged) return;
    final prefs = ref.read(preferencesProvider);
    final campus = next.campus;
    await (campus == null ? prefs.remove(activityCampusKey) : prefs.setString(activityCampusKey, campus));
  }
}

final activityFilterProvider = NotifierProvider.autoDispose<ActivityFilterNotifier, ActivityFilter>(
  ActivityFilterNotifier.new,
  name: 'activityFilter',
);
