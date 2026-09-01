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

  /// 十九位的雪花号，超出 2^53。
  ///
  /// 在 Android 上没有问题——Dart 原生的 int 是 64 位。但**不能把它当作
  /// double 处理**，也不要指望这份代码在 Web 上还能正确解析，那里的 int 就是
  /// double，这个值会被悄悄改写成另一个数字。
  final int id;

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
        id: json['id'] as int,
        name: (json['name'] as String).trim(),
        floors: json['totalFloor'] as int,
        opensAt: Duration(minutes: json['open'] as int),
        closesAt: Duration(minutes: json['close'] as int),
        order: json['num'] as int,
      );
}

/// 解析空间预约接口的信封。
///
/// 这套系统的失败是响亮的：未鉴权直接 HTTP 401 加 `{"code":401,...}`，不像门户
/// 那样返回一个装作正常的空结果。所以这里只需按 `status` 判断，不必再去检查某个
/// 「传错参数时才会变」的字段。
///
/// `status` 与 `code` 都要看：前端的拦截器以 `status` 为准，而 `code` 在换令牌
/// 失败时给出过 500，两者不是同一个东西。
List<T> parseBookingList<T>(
  Map<String, dynamic> body,
  T Function(Map<String, dynamic>) item,
) {
  if (body['status'] != true) {
    throw FormatException(
        '空间预约接口返回 status=${body['status']}，code=${body['code']}，'
        'message=${body['message']}');
  }

  final data = body['data'];
  if (data is! List) {
    throw FormatException('空间预约接口的 data 是 ${data.runtimeType}，不是数组');
  }

  return [for (final row in data) item(row as Map<String, dynamic>)];
}
