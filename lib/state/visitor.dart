import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/visitor/visitor.dart';
import '../systems/visitor/visitor_repository.dart';
import 'dependencies.dart';
import 'sources.dart';
import 'plugged.dart';

/// 人大通。Cookie 会话走会话管理器，所以从它造。
final visitorRepositoryProvider = Provider<VisitorRepository>(
  (ref) => VisitorRepository(ref.watch(sessionManagerProvider)),
  name: 'visitor',
);

VisitorRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(visitorRepositoryProvider);
}

/// 用过访客预约（打开过访客页、提交过预约）。用过的人，「今天」页才去取访客预约。
const visitorUsedKey = 'visitor.used';

final visitorUsedProvider = Provider<bool>(
  (ref) => ref.watch(preferencesProvider).getBool(visitorUsedKey) ?? false,
  name: 'visitorUsed',
);

Future<void> rememberVisitorUsed(WidgetRef ref) async {
  if (ref.read(visitorUsedProvider)) return;
  await ref.read(preferencesProvider).setBool(visitorUsedKey, true);
  ref.invalidate(visitorUsedProvider);
}

/// 自己发起的预约。访客会自己去网页上改：过了新鲜期，再打开时先画旧的、再重取，
/// 见 [Sources.visitorBookings]。
final visitorBookingsProvider = FutureProvider.autoDispose<List<VisitorBooking>>(
  (ref) => ref.plugged(visitorsData, null, ref.source(Sources.visitorBookings, () => _repo(ref).bookings(), plugs: const [visitorsData])),
  name: Sources.visitorBookings.name,
);

final visitorCampusesProvider = FutureProvider.autoDispose<List<VisitorCampus>>(
  (ref) => _repo(ref).campuses(),
  name: 'visitorCampuses',
);

final campusRulesProvider = FutureProvider.autoDispose.family<CampusRules, VisitorCampus>(
  (ref, campus) => _repo(ref).rules(campus),
  name: 'campusRules',
);

final visitorPurposesProvider = FutureProvider.autoDispose<List<String>>(
  (ref) => _repo(ref).purposes(),
  name: 'visitorPurposes',
);

final visitorApproversProvider = FutureProvider.autoDispose<List<VisitorApprover>>(
  (ref) => _repo(ref).approvers(),
  name: 'visitorApprovers',
);

final pastVisitorsProvider = FutureProvider.autoDispose<List<PastVisitor>>(
  (ref) => _repo(ref).pastVisitors(),
  name: 'pastVisitors',
);
