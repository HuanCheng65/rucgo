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

  /// 与自己有关的接口在 `/user` 下，不在 `/book` 下。
  static final _user =
      Uri.parse('https://zwlib.ruc.edu.cn/spa/static/api/user/');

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

  /// 按姓名或账号搜人，用于邀请。
  Future<List<BookingUser>> searchUsers(String key) async {
    final response = await _sessions.get(
      bookingSystem,
      _base
          .resolve('searchUser')
          .replace(queryParameters: {'searchKey': key}),
    );
    return parseBookingList(asJsonObject(response.data), BookingUser.fromJson);
  }

  /// 把账号换成下单要用的标识。
  ///
  /// 搜索给的是账号与姓名，而 `participants` 要的是用户标识，两者不是一回事。
  /// 这个接口把它们拼成 `姓名/标识` 一个串返回，得自己劈开——劈不出两段就是接口
  /// 变了，不能拿一个残缺的标识去下单。
  Future<BookingUser> verifyUser(BookingUser user) async {
    final response = await _sessions.get(
      bookingSystem,
      _base
          .resolve('verifyUsername')
          .replace(queryParameters: {'username': user.username}),
    );

    final text = parseBookingText(asJsonObject(response.data));
    final parts = text.split('/');
    if (parts.length != 2 || parts[1].isEmpty) {
      throw FormatException('verifyUsername 返回「$text」，不是「姓名/标识」两段');
    }
    return user.withId(parts[1]);
  }

  /// 下单。成功即返回，失败抛出并带上服务端给的话。
  ///
  /// 字段照抄网页组件里 `this.params` 的**真实取值**，不是照着界面上看到的样子。
  /// 这个区别害我发过一次注定失败的请求：
  ///
  /// - **`begin` 与 `end` 是分钟数，不是 `HH:mm`。**下拉框的选项是
  ///   `{label:"19:00", value:1140}`，发出去的是 `value`。照着 label 传字符串，
  ///   服务端抛异常返回 `code=500 执行异常`——不是业务拒绝，是它自己崩了，所以
  ///   报错里也读不出哪里不对。
  /// - **`seatNo` 是数字 0，不是空串。**空串只出现在
  ///   `getRoomDtoByRoomIdAndDate` 的请求里，同一个字段名在两个接口里类型不同。
  /// - `id` 与 `roomId` 是同一个值，网页两处分别取自路由与组件状态，都给。
  /// - `source` 只见过 `WEB`。原生客户端报 `WEB` 并不准确，但这是唯一已知服务端
  ///   认的值，编一个 `APP` 是拿线上下单去赌。
  /// - `teamId` 是数字 0；`extraField` 与 `batchUserDto` 即使为空也不能省。
  ///
  /// **不解析返回里的记录标识。**成功响应的形状还没有见过，凭空写一个字段名去取
  /// 它，取不到时会安静地得到 null。要取消得先把「我的预约」做出来，从那里拿。
  Future<void> book({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    List<BookingUser> participants = const [],
  }) async {
    final ids = [
      for (final user in participants)
        user.id ??
            (throw StateError('邀请人 ${user.username} 还没换到标识，不能下单')),
    ];

    final response = await _sessions.post(
      bookingSystem,
      _base.resolve('saveReservation'),
      {
        'id': room.id,
        'roomId': room.id,
        'begin': from.inMinutes,
        'end': to.inMinutes,
        'onDate': _ymd(date),
        'useType': useTypeId,
        'participants': ids.join(','),
        'filePath': '',
        'source': 'WEB',
        'seatNo': 0,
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

  /// 自己的预约记录，新的在前。
  ///
  /// 这个接口在 `/user` 下而不是 `/book` 下，基址不同。
  Future<List<Reservation>> reservations({
    int page = 1,
    int pageSize = 20,
  }) async {
    final response = await _sessions.post(
      bookingSystem,
      _user.resolve('getUserReservationList'),
      {'currentPage': page, 'pageSize': pageSize},
    );
    return parseBookingPage(asJsonObject(response.data), Reservation.fromJson);
  }

  /// 取消一条预约。
  ///
  /// **是 GET，标识拼在路径里**，不是 POST 带体。这一套接口的动词没有规律，
  /// 逐个照抄网页的调用。
  Future<void> cancel(String reservationId) async {
    final response = await _sessions.get(
      bookingSystem,
      _user.resolve('cancelBook/$reservationId'),
    );

    final body = asJsonObject(response.data);
    if (body['status'] != true) {
      throw FormatException('取消未成功：${body['message']}（code=${body['code']}）');
    }
  }

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
