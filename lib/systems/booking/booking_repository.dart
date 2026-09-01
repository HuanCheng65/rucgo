import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'booking.dart';

/// 空间预约（`jsq-v`）的数据接口。
///
/// 同一套产品在校内跑了三份：图书馆座位（zwlib）、静音舱（jyc）、研学空间
/// （yxkj）。接口完全一致，只是域名和数据各自独立，所以基址由 [bookingSystem]
/// 决定，这一层不重复三遍。
class BookingRepository {
  BookingRepository(this._sessions);

  final SessionManager _sessions;

  static final _base =
      Uri.parse('https://zwlib.ruc.edu.cn/spa/static/api/book/');

  /// 可预约的场馆。图书馆与藏书馆两处。
  Future<List<Venue>> venues() async {
    final response = await _sessions.get(
      bookingSystem,
      // `schoolId` 传空，与网页自己的请求一致：这套系统支持多校区部署，本校只有
      // 一个，空值即全部。
      _base.resolve('getVenueList').replace(queryParameters: {'schoolId': ''}),
    );
    return parseBookingList(asJsonObject(response.data), Venue.fromJson);
  }

  /// 某个场馆下的空间类型。图书馆有小组学习室、个人学习室、视听室、静音舱四类。
  Future<List<RoomType>> roomTypes(String venueId) async {
    final response = await _sessions.get(
      bookingSystem,
      _base
          .resolve('getRoomTypeList')
          .replace(queryParameters: {'venueId': venueId}),
    );
    return parseBookingList(asJsonObject(response.data), RoomType.fromJson);
  }

  /// 可预约的日期。实测只放出三天，含当天。
  Future<List<DateTime>> openDates(String venueId, String roomTypeId) async {
    final response = await _sessions.get(
      bookingSystem,
      _base.resolve('getOpenDateList').replace(queryParameters: {
        'venueId': venueId,
        'roomTypeId': roomTypeId,
      }),
    );
    return parseBookingDates(asJsonObject(response.data));
  }

  /// 某个空间类型在某一天的房间清单，连同每间房当天的可约时段。
  ///
  /// **这个接口是 POST，参数在 JSON 体里，标识要传字符串。**同一套接口的其余几
  /// 个都是 GET；发 GET 过去只会拿到一张「系统异常」的错误页，不是 JSON，看起来
  /// 像服务端坏了。标识传数字未验证过，网页自己传的是字符串，照做。
  ///
  /// 分页参数照抄网页：每页八条。这里一次取完，页数由调用方无感——一个空间类型
  /// 下实测只有四间房，不值得为它做分页界面。
  Future<List<Room>> rooms({
    required String venueId,
    required String roomTypeId,
    required DateTime date,
  }) async {
    final response = await _sessions.post(
      bookingSystem,
      _base.resolve('getRoomList'),
      {
        'venueId': venueId,
        'roomTypeId': roomTypeId,
        'pageSize': 100,
        'currentPage': 1,
        'selectDate': _ymd(date),
      },
    );
    return parseBookingPage(asJsonObject(response.data), Room.fromJson);
  }

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
