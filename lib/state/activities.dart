/// 学务中心（第二课堂）的状态：活动列表、详情与报名状态、我参与的、积分。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/activities/activities_repository.dart';
import '../systems/activities/activity.dart';
import 'dependencies.dart';

ActivitiesRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(activitiesRepositoryProvider);
}

/// 某种排法的第一页活动。往后翻页由界面自己接着取。
///
/// 「即将开始」一次取完、从近到远排，总数就是取到的条数，没有下一页。
final activitiesProvider = FutureProvider.autoDispose.family<({int total, List<ActivitySummary> activities}), ActivityFeed>(
  (ref, feed) async {
    if (feed == ActivityFeed.upcoming) {
      final all = await _repo(ref).upcoming();
      return (total: all.length, activities: all);
    }
    return _repo(ref).activities(feed);
  },
  name: 'activities',
);

final activityDetailProvider = FutureProvider.autoDispose.family<ActivityDetail, int>(
  (ref, id) => _repo(ref).detail(id),
  name: 'activityDetail',
);

/// 详情页按钮的状态。报名、取消之后作废重取。
final activityRegistrationProvider = FutureProvider.autoDispose.family<RegistrationState, int>(
  (ref, id) => _repo(ref).registration(id),
  name: 'activityRegistration',
);

/// 自己参与过的全部活动，按开始时间从晚到早。
final joinedActivitiesProvider = FutureProvider<List<JoinedActivity>>((ref) async {
  final all = await _repo(ref).joined();
  return all..sort((a, b) => b.begin.compareTo(a.begin));
}, name: 'joinedActivities');

final activityScoresProvider = FutureProvider.autoDispose<List<ScoreCategory>>(
  (ref) => _repo(ref).scores(),
  name: 'activityScores',
);
