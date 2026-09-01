import '../../auth/topology.dart';

/// 空间预约的一处部署。
///
/// 校内跑着同一套产品的多份，各占一个域名、数据互不相通，令牌也各发各的。用户
/// 不该看见这个划分——他要的是「哪儿有空房」，不是「这间房属于哪个系统」——所以
/// 站点只作为取数与回传的路由，界面上一律以校区与场馆示人。
///
/// 标识只在本站内唯一。**凡是日后还要拿回去请求服务端的东西，都得记住自己出自
/// 哪个站**：拿图书馆的房间标识去 jyc 下单，两边的雪花号都合法，服务端只会回一
/// 句读不出原因的错。
class BookingSite {
  const BookingSite({
    required this.system,
    required this.throttled,
    required this.venuesOnMainCampus,
  });

  final RemoteSystem system;

  /// 本站对同一个接口有没有限流。
  ///
  /// 2026-09-01 实测：jyc 每个接口约每 1.4 秒才放行一次，超出即回
  /// `status=false，code=500，message=访问过于频繁 请稍后再试`（HTTP 仍是 200）；
  /// 限的是接口路径，不看参数——连着取两个场馆的空间类型就会被拦下第二个。zwlib
  /// 同一接口连发六次全部正常。这是站点各自的配置，不能只在一处验证就当成通例。
  final bool throttled;

  /// 本站的场馆是否一律算在中关村校区。
  ///
  /// **这是断言，不是取来的。**zwlib 没有校区维度：`getSchoolList` 返回空数组，
  /// 场馆的 `school` 是字符串 "0"。而图书馆与藏书馆确实都在中关村，把它们与 jyc
  /// 的中关村场馆并作一组，才是用户认得的样子。
  ///
  /// 合并靠的是校区名相同。jyc 若改了名，图书馆那两处会落进单独一组——看得见的
  /// 退化，不是无声的错位。
  final bool venuesOnMainCampus;

  String get _host => system.probe.host;

  /// 业务接口的基址。
  ///
  /// yxkj 那一份在 `/jsq` 下，套这个模子会得到 404，所以它不能只靠加一个
  /// [BookingSite] 接进来。
  Uri get bookBase => Uri.parse('https://$_host/spa/static/api/book/');

  /// 与本人有关的接口在 `/user` 下，不在 `/book` 下。
  Uri get userBase => Uri.parse('https://$_host/spa/static/api/user/');
}

/// 图书馆、藏书馆。
final librarySite = BookingSite(
  system: libraryBookingSystem,
  throttled: false,
  venuesOnMainCampus: true,
);

/// 教学楼、食堂、学生社区等处，含苏州与通州校区。
final campusSite = BookingSite(
  system: campusBookingSystem,
  throttled: true,
  venuesOnMainCampus: false,
);

/// 取数时要遍历的全部站点。
///
/// 图书馆在前：三个站里它的用量最大，界面上也该先出现。
final bookingSites = [librarySite, campusSite];
