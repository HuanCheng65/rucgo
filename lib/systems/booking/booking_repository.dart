import '../../auth/session_manager.dart';
import '../json.dart';
import 'booking.dart';
import 'booking_site.dart';

/// 空间预约（`jsq-v`）的数据接口。
///
/// 同一套产品在校内跑了多份，域名与数据各自独立，令牌也各发各的。每个方法都从
/// 参数里认路——[BookingSite]，或是某个已经带着站点的对象——而不是取一个全局基址：
/// 标识只在本站内唯一，发错地方的请求两边看着都合法，服务端只回一句读不出原因的
/// 错。
class BookingRepository {
  BookingRepository(this._sessions);

  final SessionManager _sessions;

  /// 校区清单。不分校区的站点返回空清单。
  Future<List<Campus>> campuses(BookingSite site) async {
    final body = await _get(site, site.bookBase.resolve('getSchoolList'));
    return parseBookingList(body, Campus.fromJson);
  }

  /// 本站的场馆。
  Future<List<Venue>> venues(BookingSite site) async {
    final body = await _get(
      site,
      // `schoolId` 传空，与网页自己的请求一致：空值即全部校区。
      site.bookBase
          .resolve('getVenueList')
          .replace(queryParameters: {'schoolId': ''}),
    );
    return parseBookingList(body, (json) => Venue.fromJson(json, site));
  }

  /// 某个场馆下的空间类型。
  Future<List<RoomType>> roomTypes(Venue venue) async {
    final body = await _get(
      venue.site,
      venue.site.bookBase
          .resolve('getRoomTypeList')
          .replace(queryParameters: {'venueId': venue.id}),
    );
    return parseBookingList(body, (json) => RoomType.fromJson(json, venue));
  }

  /// 可预约的日期。实测只放出三天，含当天。
  Future<List<DateTime>> openDates(RoomType type) async {
    final body = await _get(
      type.site,
      type.site.bookBase.resolve('getOpenDateList').replace(queryParameters: {
        'venueId': type.venue.id,
        'roomTypeId': type.id,
      }),
    );
    return parseBookingDates(body);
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
    required RoomType type,
    required DateTime date,
  }) async {
    final body = await _post(
      type.site,
      type.site.bookBase.resolve('getRoomList'),
      {
        'venueId': type.venue.id,
        'roomTypeId': type.id,
        'pageSize': 100,
        'currentPage': 1,
        'selectDate': _ymd(date),
      },
    );
    return parseBookingPage(body, (json) => Room.fromJson(json, type));
  }

  /// 预约的用途清单。下单必须带一个。
  ///
  /// **各站的取值不同**（图书馆是学习讨论那一套，jyc 只有面试与自习），所以按站点
  /// 取，不能取一次到处用。
  Future<List<UseType>> useTypes(BookingSite site) async {
    final body = await _get(site, site.bookBase.resolve('getAllUseType'));
    return parseBookingList(body, UseType.fromJson);
  }

  /// 这间房在标准字段之外还要填什么。
  ///
  /// 图书馆的学习室返回空数组，jyc 的静音舱要「主题」与「手机号」。文字类的字段
  /// 界面自己渲染；出现下拉、多选之类就整间房挡住并指去网页，见 [ExtraField.kind]。
  Future<List<ExtraField>> extraFields(Room room) async {
    final body = await _get(
      room.site,
      room.site.bookBase
          .resolve('getRequiredOption')
          .replace(queryParameters: {'roomId': room.id}),
    );
    return parseBookingList(body, ExtraField.fromJson);
  }

  /// 按学号或工号搜人，用于添加参与人。
  ///
  /// **姓名搜不到。**站点配置里的 `searchFullname` 是 false，传姓名回来的是空
  /// 列表。关键词还要求至少两个字符，少于两个服务端直接报错，由界面压住。
  Future<List<BookingUser>> searchUsers(BookingSite site, String key) async {
    final body = await _get(
      site,
      site.bookBase
          .resolve('searchUser')
          .replace(queryParameters: {'searchKey': key}),
    );
    return parseBookingList(body, BookingUser.fromJson);
  }

  /// 把账号换成下单要用的标识。
  ///
  /// 搜索给的是账号与姓名，而 `participants` 要的是用户标识，两者不是一回事。
  /// 这个接口把它们拼成 `姓名/标识` 一个串返回，得自己劈开——劈不出两段就是接口
  /// 变了，不能拿一个残缺的标识去下单。
  ///
  /// **标识是分站点的**，在图书馆换到的标识不能拿去 jyc 下单。
  Future<BookingUser> verifyUser(BookingSite site, BookingUser user) async {
    final body = await _get(
      site,
      site.bookBase
          .resolve('verifyUsername')
          .replace(queryParameters: {'username': user.username}),
    );

    final text = parseBookingText(body);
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
  /// [extras] 是 `getRequiredOption` 那几项填好的值，按字段名给。**其中三个键要提
  /// 到顶层**，见 [_topLevelExtras]。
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
    Map<String, String> extras = const {},
  }) async {
    final ids = [
      for (final user in participants)
        user.id ??
            (throw StateError('参与人 ${user.username} 还没换到标识，不能下单')),
    ];

    final body = await _post(
      room.site,
      room.site.bookBase.resolve('saveReservation'),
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
        for (final entry in extras.entries)
          if (_topLevelExtras.contains(entry.key)) entry.key: entry.value,
        'extraField': {
          for (final entry in extras.entries)
            if (!_topLevelExtras.contains(entry.key)) entry.key: entry.value,
        },
        'batchUserDto': const {
          'classCodes': '',
          'depCodes': '',
          'usernames': '',
        },
      },
      // 下单不重试，理由见 [_send]。
      retryWhenThrottled: false,
    );

    // 信封校验与其他接口共用一套，拒绝的理由由 [BookingRejected] 带出来。
    parseBookingEnvelope(body);
  }

  /// 本站的预约记录，新的在前。
  ///
  /// 这个接口在 `/user` 下而不是 `/book` 下，基址不同。
  Future<List<Reservation>> reservations(
    BookingSite site, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final body = await _post(
      site,
      site.userBase.resolve('getUserReservationList'),
      {'currentPage': page, 'pageSize': pageSize},
    );
    return parseBookingPage(
        body, (json) => Reservation.fromJson(json, site));
  }

  /// 取消一条预约。
  ///
  /// **是 GET，标识拼在路径里**，不是 POST 带体。这一套接口的动词没有规律，
  /// 逐个照抄网页的调用。
  Future<void> cancel(Reservation reservation) async {
    final body = await _get(
      reservation.site,
      reservation.site.userBase.resolve('cancelBook/${reservation.id}'),
      // 取消不重试，理由见 [_send]。
      retryWhenThrottled: false,
    );
    parseBookingEnvelope(body);
  }

  Future<Map<String, dynamic>> _get(
    BookingSite site,
    Uri url, {
    bool retryWhenThrottled = true,
  }) =>
      _send(
        site,
        () async => asJsonObject(
            (await _sessions.get(site.system, url)).data),
        retryWhenThrottled: retryWhenThrottled,
      );

  Future<Map<String, dynamic>> _post(
    BookingSite site,
    Uri url,
    Object body, {
    bool retryWhenThrottled = true,
  }) =>
      _send(
        site,
        () async => asJsonObject(
            (await _sessions.post(site.system, url, body)).data),
        retryWhenThrottled: retryWhenThrottled,
      );

  /// 发一次请求；撞上限流就等一下再发一次。
  ///
  /// 这是本文件里唯一一处重试，而且只针对一个已经量过的失败：jyc 对**每个接口
  /// 路径**限流，约每 1.4 秒放行一次，超出即回
  /// `status=false，code=500，message=访问过于频繁 请稍后再试`。它不看参数——连着
  /// 取两个场馆的空间类型，第二个就会被拦下。zwlib 没有这道限制。
  ///
  /// 只按那句话判断，不按 `code`：500 同时也是「执行异常」的取值，认它会把服务端
  /// 自己崩了的情况也当成限流重发一遍。
  ///
  /// **写操作不在此列。**读被拦下重发一次不花什么代价；下单与取消重发一次，是替
  /// 用户又提交了一回他没按第二次的操作。写请求撞上限流就把服务端那句话给他看，
  /// 由他决定要不要再按。
  Future<Map<String, dynamic>> _send(
    BookingSite site,
    Future<Map<String, dynamic>> Function() send, {
    required bool retryWhenThrottled,
  }) async {
    if (!site.throttled || !retryWhenThrottled) return send();

    try {
      return await send();
    } on BookingRejected catch (error) {
      if (!error.throttled) rethrow;
      await Future<void>.delayed(_throttleBackoff);
      return send();
    }
  }

  /// 实测放行间隔约 1.4 秒，留一点余量。
  static const _throttleBackoff = Duration(milliseconds: 1600);

  /// 这三个附加字段不放在 `extraField` 里，而是提到请求的顶层。
  ///
  /// 网页那边是明写的：表单收上来之后，
  /// `["theme","phone","outline"].forEach(k => k in form && (top[k] = form[k], delete form[k]))`，
  /// 剩下的才是 `extraField`。读取已有记录时也是从记录顶层取 `theme`/`phone`/
  /// `outline`，两头对得上。全塞进 `extraField` 服务端就收不到主题和手机号。
  static const _topLevelExtras = {'theme', 'phone', 'outline'};

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
