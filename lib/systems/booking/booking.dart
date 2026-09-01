/// 一处可预约的场馆。图书馆、藏书馆各算一处。
class Venue {
  const Venue({
    required this.id,
    required this.name,
    required this.floors,
    required this.opensAt,
    required this.closesAt,
    required this.order,
  });

  /// 十九位的雪花号。见 [readId] 里关于类型的说明。
  final String id;

  final String name;

  /// 楼层数。场馆下面的房间按楼层组织。
  final int floors;

  /// 开放起止时刻，以「从零点起算的分钟数」表示。
  ///
  /// 服务端给的就是 480 与 1320 这样的整数，不是时间串。换算放在这里而不是界面
  /// 层：这是接口的表示方式，不该渗到界面上去。
  final Duration opensAt;
  final Duration closesAt;

  /// 服务端给的展示顺序（字段名是 `num`）。
  final int order;

  factory Venue.fromJson(Map<String, dynamic> json) => Venue(
        id: readId(json['id']),
        name: (json['name'] as String).trim(),
        floors: json['totalFloor'] as int,
        opensAt: Duration(minutes: json['open'] as int),
        closesAt: Duration(minutes: json['close'] as int),
        order: json['num'] as int,
      );
}

/// 一类空间。图书馆下面有小组学习室、个人学习室、视听室、静音舱四类。
class RoomType {
  const RoomType({
    required this.id,
    required this.venueId,
    required this.name,
    required this.order,
  });

  final String id;
  final String venueId;
  final String name;
  final int order;

  factory RoomType.fromJson(Map<String, dynamic> json) => RoomType(
        id: readId(json['id']),
        venueId: readId(json['venue']),
        name: (json['name'] as String).trim(),
        order: json['num'] as int,
      );
}

/// 自己的一条预约记录。
class Reservation {
  const Reservation({
    required this.id,
    required this.roomName,
    required this.date,
    required this.from,
    required this.to,
    required this.status,
    required this.statusText,
    required this.signText,
  });

  /// 取消时要用的标识。
  final String id;

  final String roomName;
  final DateTime date;

  /// 起止时刻，与下单时一样是从零点起算的分钟数。
  final Duration from;
  final Duration to;

  /// 服务端的状态码。0 是「已预约」，其余取值未实测。
  final int status;

  /// 状态文字，直接用服务端给的（`已预约`、`已取消` 等）。
  ///
  /// 不自己按 [status] 映射一套说法：除了 0 之外的取值都没见过，映射表只能靠猜，
  /// 猜错就是把一条记录的状态说反。服务端已经给了现成的话，照抄。
  final String statusText;

  /// 签到状态文字，同样照抄服务端。
  final String signText;

  /// 还能不能取消。状态码非 0 的记录一律不给取消入口，由服务端做最终判断。
  bool get active => status == 0;

  factory Reservation.fromJson(Map<String, dynamic> json) => Reservation(
        id: readId(json['id']),
        roomName: (json['roomName'] as String).trim(),
        date: DateTime.parse(json['onDate'] as String),
        from: Duration(minutes: json['begin'] as int),
        to: Duration(minutes: json['end'] as int),
        status: json['status'] as int,
        statusText: (json['statusDes'] as String? ?? '').trim(),
        signText: (json['signDesc'] as String? ?? '').trim(),
      );
}

/// 预约的用途。下单时必须带上一个，图书馆给了「学习讨论」等六七种。
class UseType {
  const UseType({required this.id, required this.name, required this.order});

  final String id;
  final String name;
  final int order;

  factory UseType.fromJson(Map<String, dynamic> json) => UseType(
        id: readId(json['id']),
        name: (json['name'] as String).trim(),
        order: json['num'] as int,
      );
}

/// 一个可以被邀请的人。
///
/// 搜索给的是账号与姓名，但下单时 `participants` 要的是**用户标识**，得再用
/// `verifyUsername` 换一次——那个接口把姓名与标识拼成 `姓名/标识` 一个串返回。
class BookingUser {
  const BookingUser({
    required this.username,
    required this.fullName,
    this.id,
  });

  final String username;
  final String fullName;

  /// 换取之后才有。为空表示还没确认过，不能拿去下单。
  final String? id;

  BookingUser withId(String value) =>
      BookingUser(username: username, fullName: fullName, id: value);

  factory BookingUser.fromJson(Map<String, dynamic> json) => BookingUser(
        username: (json['username'] as String? ?? '').trim(),
        fullName: (json['fullName'] as String? ?? '').trim(),
      );
}

/// 一间可预约的房间，连同它在某一天的可约情况。
class Room {
  const Room({
    required this.id,
    required this.name,
    required this.address,
    required this.floor,
    required this.capacity,
    required this.policy,
    required this.availability,
  });

  final String id;
  final String name;

  /// 服务端给好的位置描述，形如「图书馆5层」。
  final String address;

  final String floor;

  /// 容纳人数（字段名是 `galleryful`）。
  final int capacity;

  final BookPolicy policy;

  /// 所查那一天的时段情况。请求里只给了一天，所以正常只会有一条。
  final DayAvailability availability;

  factory Room.fromJson(Map<String, dynamic> json) {
    final slices = json['roomTimeSliceDtoList'] as List;
    if (slices.length != 1) {
      // 请求里 selectDate 只传了一天，回来却不是一天，说明这个接口的含义变了。
      // 静默取第一条会让界面显示另一天的空闲情况，那种错很难被发现。
      throw FormatException(
          '房间 ${json['name']} 返回了 ${slices.length} 天的时段，预期一天');
    }

    return Room(
      id: readId(json['id']),
      name: (json['name'] as String).trim(),
      address: (json['address'] as String).trim(),
      floor: readId(json['floor']),
      capacity: json['galleryful'] as int,
      policy: BookPolicy.fromJson(json['bookPolicy'] as Map<String, dynamic>),
      availability:
          DayAvailability.fromJson(slices.single as Map<String, dynamic>),
    );
  }
}

/// 一个房间在某一天的可约情况。
class DayAvailability {
  const DayAvailability({
    required this.date,
    required this.opensAt,
    required this.closesAt,
    required this.slice,
    required this.blocked,
  });

  final DateTime date;
  final Duration opensAt;
  final Duration closesAt;

  /// 时段粒度，实测为 30 分钟。
  final Duration slice;

  /// 不可约的时间段。
  ///
  /// **服务端把「已过去」和「已被约走」混在一起给**，两者都落在这个列表里，从
  /// 数据上分不开——13:39 查当天，08:00 到 14:00 全部在列。界面因此不该声称某段
  /// 是「已被别人约走」，只能说它现在约不了。
  final List<({Duration from, Duration to})> blocked;

  bool isFree(Duration from, Duration to) =>
      !blocked.any((b) => from < b.to && b.from < to);

  factory DayAvailability.fromJson(Map<String, dynamic> json) =>
      DayAvailability(
        date: DateTime.parse(json['date'] as String),
        opensAt: Duration(minutes: json['openTime'] as int),
        closesAt: Duration(minutes: json['closeTime'] as int),
        slice: Duration(minutes: json['timeSlice'] as int),
        blocked: [
          for (final range in json['disableTime'] as List)
            (
              from: Duration(minutes: (range as List)[0] as int),
              to: Duration(minutes: range[1] as int),
            ),
        ],
      );
}

/// 一个房间的预约规则。
class BookPolicy {
  const BookPolicy({
    required this.minDuration,
    required this.maxDuration,
    required this.minUsers,
    required this.maxUsers,
    required this.openDays,
  });

  final Duration minDuration;
  final Duration maxDuration;
  final int minUsers;
  final int maxUsers;

  /// 最多能提前几天约。实测为 3，与 `getOpenDateList` 返回的天数一致。
  final int openDays;

  factory BookPolicy.fromJson(Map<String, dynamic> json) => BookPolicy(
        minDuration: Duration(minutes: json['minTime'] as int),
        maxDuration: Duration(minutes: json['maxTime'] as int),
        minUsers: json['minUser'] as int,
        maxUsers: json['maxUser'] as int,
        openDays: json['openDays'] as int,
      );
}

/// 把标识统一读成字符串。
///
/// **同一套接口里，标识的 JSON 类型并不一致**：`getVenueList` 给的是数字
/// （`1931943008868405248`），`getRoomList` 给的是字符串（`"1963794548255035392"`）。
/// 这些是十九位的雪花号，超出 2^53——服务端显然是为了躲开 JavaScript 的精度问题
/// 才在一部分接口上改成字符串的，但没有改干净。
///
/// 一律按字符串保存，而不是一律转成 int：它们只用来回传给服务端和做相等比较，
/// 从不参与运算，转成整数只会平白多一次可能出错的转换。
String readId(Object? raw) => switch (raw) {
      String value => value,
      int value => '$value',
      _ => throw FormatException('标识既不是字符串也不是整数：$raw'),
    };

/// 服务端明确拒绝了这次请求。
///
/// 与解析失败分开：解析失败是我们把它的话读错了，这个是它把话说清楚了而我们不
/// 该做。理由五花八门——有人抢先、超出额度、被拉黑、不允许邀请自己——每一种的
/// 下一步都不同，收成一句「操作失败」等于把信息全扔了。
///
/// [toString] 只给服务端那句话，不带类名与信封字段：它会原样显示给用户，而
/// 「status=false，code=500」对用户没有意义。想知道更多的看 [code]。
class BookingRejected implements Exception {
  const BookingRejected({required this.message, this.code});

  final String message;
  final int? code;

  @override
  String toString() => message.isEmpty ? '请求被拒绝（code=$code）' : message;
}

/// 解析空间预约接口的信封，取出其中的数组。
///
/// 这套系统的失败是响亮的：未鉴权直接 HTTP 401 加 `{"code":401,...}`，不像门户
/// 那样返回一个装作正常的空结果。所以这里只需按 `status` 判断，不必再去检查某个
/// 「传错参数时才会变」的字段。
List<T> parseBookingList<T>(
  Map<String, dynamic> body,
  T Function(Map<String, dynamic>) item,
) =>
    [
      for (final row in _asList(_payload(body)))
        item(row as Map<String, dynamic>),
    ];

/// 解析分页接口的信封。房间清单是分页的，其余几个不是。
List<T> parseBookingPage<T>(
  Map<String, dynamic> body,
  T Function(Map<String, dynamic>) item,
) {
  final data = _payload(body);
  if (data is! Map<String, dynamic>) {
    throw FormatException('分页接口的 data 是 ${data.runtimeType}，不是对象');
  }
  return [
    for (final row in _asList(data['pageList']))
      item(row as Map<String, dynamic>),
  ];
}

/// 解析只返回一串日期的接口。
List<DateTime> parseBookingDates(Map<String, dynamic> body) => [
      for (final day in _asList(_payload(body))) DateTime.parse(day as String),
    ];

/// 解析 `data` 是一个字符串的接口。`verifyUsername` 就把「姓名/标识」拼成一串。
String parseBookingText(Map<String, dynamic> body) {
  final data = _payload(body);
  return data is String
      ? data
      : throw FormatException('预期是字符串，实际是 ${data.runtimeType}');
}

/// 只校验信封，不取内容。用在没有返回值的写操作上。
void parseBookingEnvelope(Map<String, dynamic> body) => _payload(body);

Object? _payload(Map<String, dynamic> body) {
  if (body['status'] != true) {
    throw BookingRejected(
      message: '${body['message'] ?? ''}'.trim(),
      code: body['code'] is int ? body['code'] as int : null,
    );
  }
  return body['data'];
}

/// 断定这一处必须是数组。
///
/// 直接写 `as List` 抛出的是类型错误，只说「不是 List」，看不出是哪个接口、哪个
/// 字段。这几个接口的形状各不相同，出错时最需要知道的恰恰是这一点。
List<dynamic> _asList(Object? raw) => raw is List
    ? raw
    : throw FormatException('预期是数组，实际是 ${raw.runtimeType}');
