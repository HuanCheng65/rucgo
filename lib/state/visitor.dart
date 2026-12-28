import 'dart:convert';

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

/// 上次提交时选的校区、校门、事由、审批人，下次预填。访客本人的信息不在其中。
const visitorLastKey = 'visitor.last';

class VisitorLast {
  const VisitorLast({
    required this.campus,
    required this.gates,
    required this.purpose,
    this.detail = '',
    this.approvers = const {},
  });

  factory VisitorLast.of(VisitorRequest r) => VisitorLast(
        campus: r.campus.id,
        gates: {for (final g in r.gates) g.id},
        purpose: r.purpose,
        detail: r.purposeDetail,
        approvers: {for (final a in r.approvers) a.id},
      );

  factory VisitorLast.fromJson(Map<String, dynamic> json) => VisitorLast(
        campus: json['campus'] as String,
        gates: {...(json['gates'] as List).cast<String>()},
        purpose: json['purpose'] as String,
        detail: json['detail'] as String,
        approvers: {...(json['approvers'] as List).cast<String>()},
      );

  final String campus;

  /// 校门是按校区的，换了校区就不能用。
  final Set<String> gates;
  final String purpose;
  final String detail;
  final Set<String> approvers;

  Map<String, Object> toJson() => {
        'campus': campus,
        'gates': [...gates],
        'purpose': purpose,
        'detail': detail,
        'approvers': [...approvers],
      };
}

final visitorLastProvider = Provider<VisitorLast?>(
  (ref) => switch (ref.watch(preferencesProvider).getString(visitorLastKey)) {
    final String text => VisitorLast.fromJson(jsonDecode(text) as Map<String, dynamic>),
    null => null,
  },
  name: 'visitorLast',
);

Future<void> rememberVisitorLast(WidgetRef ref, VisitorRequest request) async {
  await ref.read(preferencesProvider).setString(visitorLastKey, jsonEncode(VisitorLast.of(request).toJson()));
  ref.invalidate(visitorLastProvider);
}

/// 填到一半的一位访客。证件类型还没选时为空。
typedef VisitorDraftPerson = ({
  String name,
  String phone,
  String number,
  String plate,
  String unit,
  IdentityType? type,
  PlateColor plateColor,
});

/// 填到一半离开的预约。
class VisitorDraft {
  const VisitorDraft({
    required this.campus,
    required this.days,
    required this.gates,
    required this.people,
    required this.purpose,
    required this.detail,
    required this.approvers,
  });

  final VisitorCampus campus;
  final Set<DateTime> days;
  final Set<String> gates;
  final List<VisitorDraftPerson> people;
  final String? purpose;
  final String detail;
  final Set<String> approvers;
}

/// 访客预约的草稿，**只留在内存里**：里面有别人的证件号与手机号，不写进磁盘。退出应用就
/// 没有了；换身份时整个界面重建，也跟着没有。
class VisitorDraftNotifier extends Notifier<VisitorDraft?> {
  @override
  VisitorDraft? build() => null;

  void keep(VisitorDraft draft) => state = draft;

  void clear() => state = null;
}

final visitorDraftProvider =
    NotifierProvider<VisitorDraftNotifier, VisitorDraft?>(VisitorDraftNotifier.new, name: 'visitorDraft');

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
