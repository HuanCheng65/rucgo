import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/booking/booking.dart';
import '../systems/booking/booking_repository.dart';
import '../systems/booking/booking_site.dart';
import '../systems/booking/space_catalog.dart';
import 'dependencies.dart';
import 'sources.dart';
import 'plugged.dart';

/// 空间预约的数据。
BookingRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(bookingRepositoryProvider);
}

/// 全部站点的场馆，按校区归组。键是「不分校区的那份部署归入的校区名」，那是一
/// 个本地化字符串，只有界面知道。
final spaceCatalogProvider = FutureProvider.family<SpaceCatalog, String>(
  (ref, mainCampus) =>
      ref.plugged(spaceCatalogData, null, loadSpaceCatalog(_repo(ref), mainCampusName: mainCampus)),
  name: 'spaceCatalog',
);

/// 一处场馆下的空间类型。
///
/// 不随页面丢：来回翻场馆恰恰是最容易撞上限流的操作，取过的就留着。
final roomTypesProvider = FutureProvider.family<List<RoomType>, Venue>(
  (ref, venue) => ref.plugged(roomTypesData, venue, _repo(ref).roomTypes(venue)),
  name: 'roomTypes',
);

/// 某类空间可约的那几天。
final openDatesProvider = FutureProvider.autoDispose.family<List<DateTime>, RoomType>(
  (ref, type) => ref.plugged(openDatesData, type, _repo(ref).openDates(type)),
  name: 'openDates',
);

/// 某类空间某一天的房间与占用情况。约成、取消之后作废。
final roomsProvider =
    FutureProvider.autoDispose.family<List<Room>, (RoomType, DateTime)>(
  (ref, key) => ref.plugged(roomsData, key, _repo(ref).rooms(type: key.$1, date: key.$2)),
  name: 'rooms',
);

/// 按学号或工号搜人。键是站点与关键词：标识只在本站内认。
final userSearchProvider = FutureProvider.autoDispose
    .family<List<BookingUser>, (BookingSite, String)>(
  (ref, key) => _repo(ref).searchUsers(key.$1, key.$2),
  name: 'userSearch',
);

/// 自己的预约，两份部署的记录合成一张清单，近的在前。
///
/// 用户不该在这里也面对「图书馆的预约在这边、教学楼的在那边」——他约了什么就是
/// 他约了什么。
///
/// 这里不像场馆清单那样按站点兜住失败：少了一半的预约记录而界面看着正常，比整
/// 页报错危险得多——那会让人以为自己没约过，从而重复预约或错过签到。
final myReservationsProvider =
    FutureProvider.autoDispose<List<Reservation>>((ref) => ref.plugged(bookingsData, null, ref.source(Sources.reservations, () async {
  final repo = _repo(ref);
  final perSite = await Future.wait(
      [for (final site in bookingSites) repo.reservations(site)]);
  return [for (final list in perSite) ...list]
    ..sort((a, b) {
      final day = b.date.compareTo(a.date);
      return day != 0 ? day : b.from.compareTo(a.from);
    });
},
        // 预约开始、结束时，状态（待签到、进行中、已结束）跟着变：到点重取。
        expiresAt: (records) => nextAfter([
              for (final r in records)
                if (r.active) ...[r.date.add(r.from), r.date.add(r.to)],
            ], DateTime.now()),
        plugs: const [bookingsData])), name: Sources.reservations.name);
