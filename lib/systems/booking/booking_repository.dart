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

  /// 预约的用途清单。下单必须带一个。
  Future<List<UseType>> useTypes() async {
    final response = await _sessions.get(
      bookingSystem,
      _base.resolve('getAllUseType'),
    );
    return parseBookingList(asJsonObject(response.data), UseType.fromJson);
  }

  /// 这间房在标准字段之外还要填什么。
  ///
  /// 实测学习室返回空数组。**非空时本客户端约不了**：那是一张服务端下发的动态
  /// 表单，字段名与校验规则都在响应里，照搬一套表单引擎不是眼下该做的事。返回
  /// 原始条目，由界面据此挡住下单并指去网页，而不是把缺字段的请求发出去等服务端
  /// 报一个看不懂的错。
  Future<List<dynamic>> extraFields(String roomId) async {
    final response = await _sessions.get(
      bookingSystem,
      _base
          .resolve('getRequiredOption')
          .replace(queryParameters: {'roomId': roomId}),
    );
    return parseBookingList(
        asJsonObject(response.data), (row) => row as dynamic);
  }

  /// 下单。成功即返回，失败抛出并带上服务端给的话。
  ///
  /// 字段照抄网页自己发的那一份，一个不多一个不少。几处需要说明：
  ///
  /// - `id` 与 `roomId` 是同一个值。网页那边 `id` 取自路由参数、`roomId` 取自组件
  ///   状态，两者本来就指向同一间房；服务端要哪一个不清楚，都给。
  /// - `source` 只见过 `WEB` 这一个取值。原生客户端报 `WEB` 并不准确，但这是唯一
  ///   已知服务端认的值，编一个 `APP` 是拿线上下单去赌。
  /// - `teamId` 初值是数字 0，不是空串。
  /// - `extraField` 与 `batchUserDto` 在没有额外字段、没有邀请人时是空的，但不能
  ///   省：网页每次都发，缺字段的请求没验过。
  ///
  /// **不解析返回里的记录标识。**成功响应的形状还没有见过，凭空写一个字段名去取
  /// 它，取不到时会安静地得到 null。要取消得先把「我的预约」做出来，从那里拿。
  Future<void> book({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
  }) async {
    final response = await _sessions.post(
      bookingSystem,
      _base.resolve('saveReservation'),
      {
        'id': room.id,
        'roomId': room.id,
        'begin': _clock(from),
        'end': _clock(to),
        'onDate': _ymd(date),
        'useType': useTypeId,
        'participants': '',
        'filePath': '',
        'source': 'WEB',
        'seatNo': '',
        'teamId': 0,
        'extraField': const <String, Object?>{},
        'batchUserDto': const {
          'classCodes': '',
          'depCodes': '',
          'usernames': '',
        },
      },
    );

    final body = asJsonObject(response.data);
    if (body['status'] != true) {
      throw FormatException('预约未成功：${body['message']}（code=${body['code']}）');
    }
  }

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';

  /// 服务端的起止时间是 `HH:mm` 的字符串，不是分钟数——与房间清单里的表示法
  /// 不同，同一套接口里这两种写法并存。
  static String _clock(Duration at) =>
      '${(at.inMinutes ~/ 60).toString().padLeft(2, '0')}:'
      '${(at.inMinutes % 60).toString().padLeft(2, '0')}';
}
