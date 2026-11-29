import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'sports.dart';
import 'traffic.dart';

/// 体育场馆预约的数据接口。
///
/// 基址是 `https://cgyy.ruc.edu.cn/venue-server`，**每个请求都要签名**（连不需要
/// 会话的那几个也要），由 [sportsVenueSystem] 的签名器统一加上，这里不必操心。
class SportsRepository {
  SportsRepository(this._sessions);

  final SessionManager _sessions;

  static final _base = Uri.parse('https://cgyy.ruc.edu.cn/venue-server');

  static Uri _url(String path, [Map<String, String> query = const {}]) =>
      Uri.parse('$_base$path')
          .replace(queryParameters: query.isEmpty ? null : query);

  /// 全部场馆与其下的场地。
  ///
  /// 这个接口**不吃任何参数，一次给全**（实测九处场馆、41 个场地），也不需要会话
  /// ——但仍然要签名。因此场馆列表可以在用户登录之前就摆出来。
  Future<List<SportsVenue>> venues() async {
    final response = await _sessions.get(
      sportsVenueSystem,
      _url('/api/front/website/venue/site/info'),
    );

    final data = sportsObject(asJsonObject(response.data));
    final grouped = data['venueSiteInfo'];
    if (grouped is! Map) {
      throw FormatException('场地清单的 venueSiteInfo 是 ${grouped.runtimeType}，不是对象');
    }

    // 外层的键是场馆标识，但每一行里也带着 venueId 与 venueName，用行里的更稳当
    // ——键名的含义是推断出来的，字段名是服务端明写的。
    final venues = <int, List<SportsSite>>{};
    final names = <int, String>{};
    for (final rows in grouped.values) {
      if (rows is! List) continue;
      for (final row in rows) {
        final site = SportsSite.fromJson(row as Map<String, dynamic>);
        (venues[site.venueId] ??= []).add(site);
        names[site.venueId] = site.venueName;
      }
    }

    return [
      for (final entry in venues.entries)
        SportsVenue(
          id: entry.key,
          name: names[entry.key] ?? '',
          sites: entry.value,
        ),
    ];
  }

  /// 某个场地在某一天的整张「场地 × 时段」表。
  ///
  /// **不传 `hasReserveInfo`。**那个参数会让服务端把每一格是谁约的一并带回来
  /// （姓名、手机号），网页只在管理员身份下才加它。我们不需要，也不该要。
  Future<SportsDay> day({required int siteId, required DateTime date}) async {
    final day = _ymd(date);
    final response = await _sessions.get(
      sportsVenueSystem,
      _url('/api/reservation/day/info', {
        'venueSiteId': '$siteId',
        'searchDate': day,
      }),
    );

    return SportsDay.fromJson(sportsObject(asJsonObject(response.data)), day);
  }

  /// [site] 此刻的人流，见 [SiteTraffic]。不需要会话，没登录也能看。
  Future<SiteTraffic> traffic(TrafficSite site) async {
    final response = await _sessions.getPublic(
      sportsVenueSystem,
      // `todayDataType` 网页传 1；传 0 回的一样，照网页写。
      _url('/api/handler/monitor_site', {'siteId': '${site.id}', 'todayDataType': '1'}),
    );
    return SiteTraffic.fromJson(site, asJsonObject(response.data), DateTime.now());
  }

  // 「我的预约」暂缺，是有意的。接口已经找到并跑通：**`GET /api/orders/mine`**
  // （`/api/orders` 是管理员的，学生调它回 `code=250 订单列表只支持管理员查看！`），
  // 分页是标准的 Spring Data 信封 `{content, totalElements, totalPages, …}`。
  //
  // 缺的是**每一行长什么样**——2026-09-01 实测本人 `content` 是空数组，一条真实记录
  // 都没有。照着字段名猜一个模型出来，等真有记录时多半对不上，而那时的错会以「记录
  // 显示不全」的样子出现，很难查。等有了一条真实记录再补。
  //
  // 单条详情是 `GET /api/orders/{id}`，回 `{venueInfoBean, orderInfo,
  // orderDetailList, orderBuddyList, orderBatchInfo}`，同样没验过。

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
