/// 网上办事大厅的预约模块（`site/reservation/*`）。
///
/// 与空间预约（`jsq-v`）是两套完全不同的东西，只是用户看来都叫「预约」：
/// 那边是场馆→空间类型→房间，时段以分钟数表示；这边是预约大厅→资源→时段格，
/// 时段是「日期 × 时段模板」的二维表，标识叫 `time_id`，跨日期复用。
library;

/// 一个「预约大厅」。每处学生社区的每一层各算一个。
class ReserveHall {
  const ReserveHall({
    required this.id,
    required this.name,
    required this.status,
  });

  /// 大厅标识，即网页 `/v2/reserve/hallView?id=` 里的那个数。
  final int id;

  final String name;

  /// 服务端的状态。**1 在用，2 已下线**，还见过 0（未见说明）。
  final int status;

  bool get open => status == 1;

  factory ReserveHall.fromJson(Map<String, dynamic> json) => ReserveHall(
        id: json['id'] as int,
        name: (json['name'] as String).trim(),
        status: json['status'] as int,
      );
}

/// 一处可预约的资源：一间会议室、一间面试间、一处社区空间。
class ReserveResource {
  const ReserveResource({
    required this.hallId,
    required this.id,
    required this.name,
    required this.campus,
    required this.building,
    required this.address,
    required this.capacity,
    required this.department,
  });

  final int hallId;
  final int id;
  final String name;

  /// 校区与楼宇由服务端在 `json_address` 里给好，不必自己从名字里猜。
  final String campus;
  final String building;
  final String address;

  final int capacity;

  /// 归口部门。资源按部门与身份控可见，看不到的会明确拒绝而不是静默消失。
  final String department;

  factory ReserveResource.fromJson(Map<String, dynamic> json, int hallId) {
    final address = json['json_address'];
    String at(String key) =>
        address is Map ? '${address[key] ?? ''}'.trim() : '';

    return ReserveResource(
      hallId: hallId,
      id: json['id'] as int,
      name: (json['name'] as String).trim(),
      campus: at('campus_name'),
      building: at('build_name'),
      address: at('detailed_address'),
      capacity: json['capacity'] as int,
      department: '${json['duty_depart_name'] ?? ''}'.trim(),
    );
  }
}

/// 一格时段：某一天的某一个时段模板。
///
/// **`timeId` 是模板的标识，不是这一格的标识。**同一个 `time_id` 会出现在每一天，
/// 下单时要连着日期一起给。
class ReserveSlot {
  const ReserveSlot({
    required this.timeId,
    required this.date,
    required this.label,
    required this.from,
    required this.to,
    required this.status,
    required this.margin,
    required this.total,
    required this.opensOn,
  });

  final int timeId;
  final DateTime date;

  /// 服务端给的时段文字，形如 `9:00-10:00`。
  final String label;

  /// 从零点起算的起止时刻，由 [label] 解析而来。
  final Duration from;
  final Duration to;

  /// 服务端的状态码。**只有 1 是可约**，实测还见过 0（已过去）与 5（尚未开放）。
  ///
  /// 其余取值没见过，一律按不可约处理，但把原值留着——凭空补一张映射表，猜错就是
  /// 把不能约的说成能约。
  final int status;

  /// 余量与总量。面试间这类资源总量是 1，社区空间可能大于 1。
  final int margin;
  final int total;

  /// 尚未开放时，从哪天起可以约。状态 5 的格子带这个字段。
  final DateTime? opensOn;

  bool get bookable => status == 1 && margin > 0;

  factory ReserveSlot.fromJson(Map<String, dynamic> json) {
    final row = json['row'];
    if (row is! Map) {
      throw FormatException('时段格里的 row 是 ${row.runtimeType}，不是对象');
    }
    final label = (json['yaxis'] as String).trim();
    final (from, to) = parseSlotLabel(label);
    final opens = row['time'];

    return ReserveSlot(
      timeId: json['time_id'] as int,
      date: DateTime.parse(json['date'] as String),
      label: label,
      from: from,
      to: to,
      status: row['status'] as int,
      margin: row['margin'] as int,
      total: row['total'] as int,
      opensOn: opens is String && opens.isNotEmpty
          ? DateTime.parse(opens)
          : null,
    );
  }
}

/// 把 `9:00-10:00` 这样的时段文字解析成起止时刻。
///
/// **小时可能不补零**（`9:00` 而不是 `09:00`），秒可能有也可能没有（网页里就按
/// 长度判断过 `09:00:00` 这一种）。解析不出来直接抛：时段读错一位，人就会在错误
/// 的时间去。
(Duration, Duration) parseSlotLabel(String label) {
  final parts = label.split('-');
  if (parts.length != 2) {
    throw FormatException('时段「$label」不是「起-止」两段');
  }
  return (_clock(parts[0], label), _clock(parts[1], label));
}

Duration _clock(String text, String label) {
  final bits = text.trim().split(':');
  if (bits.length < 2) throw FormatException('时段「$label」里的「$text」不是时刻');

  final hour = int.tryParse(bits[0]);
  final minute = int.tryParse(bits[1]);
  if (hour == null || minute == null) {
    throw FormatException('时段「$label」里的「$text」不是时刻');
  }
  return Duration(hours: hour, minutes: minute);
}

/// 自己的一条预约记录。
class ReserveOrder {
  const ReserveOrder({
    required this.id,
    required this.resourceId,
    required this.resourceName,
    required this.address,
    required this.periodText,
    required this.statusText,
    required this.cancellable,
  });

  /// 取消时要用的标识（服务端字段名是 `appointment_id`）。
  final int id;

  final int resourceId;
  final String resourceName;

  /// 详细地点，服务端给好的一句话。
  final String address;

  /// 约的是哪些时段，服务端拼好的一句话。逐段的结构在 `period_list` 里，那个要按
  /// 时段取消时才用得上，本客户端不做。
  final String periodText;

  /// 状态文字，照抄服务端。
  final String statusText;

  /// 还能不能取消。服务端自己给了这个判断，不要按状态文字反推。
  final bool cancellable;

  /// 字段名照抄网页的表格列定义（2026-09-01 从前端包读出）：`id` 编号、
  /// `resource_name` 资源、`resource_address` 详细地点、`create_time` 创建时间、
  /// `pay_money` 费用、`status_name` 状态、`remake` 备注。
  ///
  /// **`remake` 是服务端的拼写**（remark 写错了），`is_cancle` 同理。照抄，不要
  /// 「顺手改对」——改了就取不到值。
  factory ReserveOrder.fromJson(Map<String, dynamic> json) => ReserveOrder(
        id: json['id'] as int,
        resourceId: json['resource_id'] as int,
        resourceName: '${json['resource_name'] ?? ''}'.trim(),
        address: '${json['resource_address'] ?? ''}'.trim(),
        periodText: '${json['period_text'] ?? ''}'.trim(),
        statusText: '${json['status_name'] ?? ''}'.trim(),
        cancellable: json['is_cancle'] == 1 || json['is_cancel'] == 1,
      );
}

/// 办事大厅明确拒绝了这次请求。
///
/// 与空间预约的 [BookingRejected] 同一个用意：服务端把话说清楚了，那句话要原样
/// 给用户看，不该被收成一句「操作失败」。
class ReserveRejected implements Exception {
  const ReserveRejected({required this.message, required this.code});

  final String message;

  /// 服务端的 `e`。**按字符串存**，理由见 [parseReserveEnvelope]。
  final String code;

  @override
  String toString() => message.isEmpty ? '请求被拒绝（e=$code）' : message;
}

/// 解析办事大厅的信封 `{e, m, d}`，取出 `d`。
///
/// **`e` 必须按字符串比。**成功时它是整数 `0`，出错时是字符串 `"10042"`、`"1"`
/// ——同一个字段两种 JSON 类型。按数字比，出错的那一支会被当成成功，接着在
/// `d` 上炸出一个读不出原因的类型错误：失败时 `d` 是空数组，成功时才是对象。
Object? parseReserveEnvelope(Map<String, dynamic> body) {
  final code = '${body['e']}';
  if (code != '0') {
    throw ReserveRejected(message: '${body['m'] ?? ''}'.trim(), code: code);
  }
  return body['d'];
}

/// 解析 `d` 是对象的接口。
Map<String, dynamic> reserveObject(Map<String, dynamic> body) {
  final data = parseReserveEnvelope(body);
  return data is Map<String, dynamic>
      ? data
      : throw FormatException('预期是对象，实际是 ${data.runtimeType}');
}
