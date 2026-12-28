import 'dart:convert';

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

abstract final class BookingKeys {
  /// 上次选的空间，见 [LastSpace]。
  static const space = 'booking.space';

  /// 上次用的预约类型：站点的域名 → 类型标识。各站的类型清单不同。
  static const useTypes = 'booking.useTypes';

  /// 最近同行人，见 [CompanionsNotifier]。
  static const companions = 'booking.companions';

  static const all = {space, useTypes, companions};
}

/// 上次选的空间：场馆与其中的空间类型。学校撤掉了的，界面退回默认的那一处。
typedef LastSpace = ({String venue, String type});

class LastSpaceNotifier extends Notifier<LastSpace?> {
  @override
  LastSpace? build() => switch (ref.watch(preferencesProvider).getStringList(BookingKeys.space)) {
        [final venue, final type] => (venue: venue, type: type),
        _ => null,
      };

  Future<void> remember(RoomType type) {
    state = (venue: type.venue.id, type: type.id);
    return ref.read(preferencesProvider).setStringList(BookingKeys.space, [type.venue.id, type.id]);
  }
}

final lastSpaceProvider = NotifierProvider<LastSpaceNotifier, LastSpace?>(LastSpaceNotifier.new, name: 'lastSpace');

/// 上次用的预约类型，见 [BookingKeys.useTypes]。
class LastUseTypes extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => switch (ref.watch(preferencesProvider).getString(BookingKeys.useTypes)) {
        final String text => (jsonDecode(text) as Map).cast<String, String>(),
        null => const {},
      };

  Future<void> remember(BookingSite site, String useTypeId) {
    state = {...state, site.bookBase.host: useTypeId};
    return ref.read(preferencesProvider).setString(BookingKeys.useTypes, jsonEncode(state));
  }
}

final lastUseTypesProvider =
    NotifierProvider<LastUseTypes, Map<String, String>>(LastUseTypes.new, name: 'lastUseTypes');

/// 最近同行人：约成时一起去的，最近的在前。只记学号与姓名，不记标识：标识是分站点
/// 发的，再用时在那个站点上重新换。
class CompanionsNotifier extends Notifier<List<BookingUser>> {
  static const _keep = 8;

  @override
  List<BookingUser> build() => switch (ref.watch(preferencesProvider).getString(BookingKeys.companions)) {
        final String text => [
            for (final u in jsonDecode(text) as List)
              BookingUser(username: (u as Map)['username'] as String, fullName: u['fullName'] as String),
          ],
        null => const [],
      };

  Future<void> remember(List<BookingUser> people) async {
    if (people.isEmpty) return;
    final known = {for (final p in people) p.username};
    state = [...people, for (final p in state) if (!known.contains(p.username)) p].take(_keep).toList();
    await ref.read(preferencesProvider).setString(
          BookingKeys.companions,
          jsonEncode([for (final p in state) {'username': p.username, 'fullName': p.fullName}]),
        );
  }
}

final companionsProvider =
    NotifierProvider<CompanionsNotifier, List<BookingUser>>(CompanionsNotifier.new, name: 'companions');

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
