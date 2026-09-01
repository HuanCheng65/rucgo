import '../../net/http_client.dart';
import 'booking.dart';
import 'booking_repository.dart';
import 'booking_site.dart';

/// 一个校区，及其下的场馆。
class CampusGroup {
  const CampusGroup({required this.name, required this.venues});

  final String name;
  final List<Venue> venues;
}

/// 一个站点取回来的场馆，连同它的校区名。
class SiteVenues {
  const SiteVenues({
    required this.site,
    required this.venues,
    required this.campusNames,
  });

  final BookingSite site;
  final List<Venue> venues;

  /// 校区标识到校区名。不分校区的站点这份是空的。
  final Map<String, String> campusNames;
}

/// 可预约的空间，按校区归组。
///
/// **跨站点合并。**同一套产品在校内跑了两份（图书馆一份、其余场馆一份），但那是
/// 部署上的事，学生想的是「哪儿有空房」。所以这里把两份的场馆并成一份清单，界面
/// 上只剩校区与场馆。
class SpaceCatalog {
  const SpaceCatalog({required this.campuses, required this.failures});

  final List<CampusGroup> campuses;

  /// 没取回来的站点，连同原因。
  ///
  /// 一份部署出问题不该把另一份也拖下水——图书馆能约就该能约。但也不能装作没发生：
  /// 界面上要留一行说明，否则少了一批场馆而没有任何迹象。
  final Map<BookingSite, Object> failures;

  bool get isEmpty => campuses.isEmpty;

  /// 默认落在哪个场馆：第一个校区的第一处。
  Venue? get first => campuses.firstOrNull?.venues.firstOrNull;
}

/// 把各站点的场馆按校区归组。
///
/// **归组只认校区名。**两份部署之间没有共同的校区标识——一份根本没有校区这一维
/// （`getSchoolList` 返回空数组、场馆的 `school` 是字符串 "0"），另一份的标识是
/// 它自己的雪花号。名字是唯一能对上的东西。对不上时那些场馆会落进单独一组，是看
/// 得见的退化，不是无声的错位。
///
/// [mainCampusName] 是 [BookingSite.venuesOnMainCampus] 那几处场馆要归入的校区。
List<CampusGroup> groupByCampus(
  List<SiteVenues> loaded, {
  required String mainCampusName,
}) {
  final byCampus = <String, List<Venue>>{};

  for (final site in loaded) {
    for (final venue in site.venues) {
      final name = site.site.venuesOnMainCampus
          ? mainCampusName
          // 校区名查不到就退回场馆自己的名字，让它单独成一组。并进某个已有的组
          // 是在替服务端做主，而这一步错了，人会跑错校区。
          : site.campusNames[venue.campusId] ?? venue.name;
      (byCampus[name] ??= []).add(venue);
    }
  }

  // 先按站点、再按站点自己给的次序排。
  //
  // 只按 `order` 排会把两份部署交错开：两边的序号都从 1 起，图书馆（1）与藏书馆
  // （2）之间会挤进对面所有序号为 1 的场馆，读起来像随机排列。
  for (final venues in byCampus.values) {
    venues.sort((a, b) {
      final site = bookingSites
          .indexOf(a.site)
          .compareTo(bookingSites.indexOf(b.site));
      return site != 0 ? site : a.order.compareTo(b.order);
    });
  }

  return [
    for (final entry in byCampus.entries)
      CampusGroup(name: entry.key, venues: entry.value),
  ];
}

/// 取回全部站点的场馆并归组。
Future<SpaceCatalog> loadSpaceCatalog(
  BookingRepository booking, {
  required String mainCampusName,
}) async {
  final loaded = <SiteVenues>[];
  final failures = <BookingSite, Object>{};

  // 站点之间互不相干，同时取。限流是按站点、按接口路径算的，并发不会撞上。
  await Future.wait([
    for (final site in bookingSites)
      () async {
        try {
          // 不分校区的站点不必问校区清单，它返回的就是空数组。
          final campuses = site.venuesOnMainCampus
              ? const <Campus>[]
              : await booking.campuses(site);

          loaded.add(SiteVenues(
            site: site,
            venues: await booking.venues(site),
            campusNames: {for (final c in campuses) c.id: c.name},
          ));
        } on SessionExpired {
          // 会话失效要一路抛到界面去唤起登录，不能记成「这个站点坏了」——两份
          // 部署共用同一个认证方，一个要登录就是都要登录。
          rethrow;
        } catch (error) {
          // 这里是唯一一处按站点兜住失败的地方，为的是让另一份部署照常可用。
          // 兜住不等于咽下：原因原样记下来，由 [SpaceCatalog.failures] 显示。
          failures[site] = error;
        }
      }(),
  ]);

  // 并发完成的顺序不定，按站点自己的次序排回来——图书馆要排在前面。
  loaded.sort((a, b) => bookingSites
      .indexOf(a.site)
      .compareTo(bookingSites.indexOf(b.site)));

  return SpaceCatalog(
    campuses: groupByCampus(loaded, mainCampusName: mainCampusName),
    failures: failures,
  );
}
