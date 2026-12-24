/// 办事大厅预约模块（`site/reservation/*`）的状态：大厅里的资源、资源详情、时段、
/// 自己的预约。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/reserve/reserve.dart';
import '../systems/reserve/reserve_repository.dart';
import 'dependencies.dart';
import 'plugged.dart';

ReserveRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(reserveRepositoryProvider);
}

/// 一个预约大厅里的资源。清单本身不随日期变，按今天取。
final reserveResourcesProvider = FutureProvider.autoDispose.family<List<ReserveResource>, int>(
  (ref, hallId) =>
      ref.plugged(communityData, hallId, _repo(ref).resources(hallId: hallId, date: DateTime.now())),
  name: 'reserveResources',
);

/// 一处资源的详情。
final reserveResourceProvider = FutureProvider.autoDispose.family<ReserveResourceDetail, int>(
  (ref, id) => ref.plugged(communityDetailData, id, _repo(ref).resource(id)),
  name: 'reserveResource',
);

/// 一处资源在一段日期里的时段格，按日期分组。
final reserveSlotsProvider =
    FutureProvider.autoDispose.family<Map<DateTime, List<ReserveSlot>>, ({int resource, DateTime from, DateTime to})>(
  (ref, key) => ref.plugged(
    communitySlotsData,
    key,
    _repo(ref).availability(resourceId: key.resource, from: key.from, to: key.to),
  ),
  name: 'reserveSlots',
);

/// 自己的预约记录（第一页）。
final reserveOrdersProvider = FutureProvider.autoDispose<List<ReserveOrder>>(
  (ref) => ref.plugged(spacesData, null, _repo(ref).orders()),
  name: 'reserveOrders',
);
