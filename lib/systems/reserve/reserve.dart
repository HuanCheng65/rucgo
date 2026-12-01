/// 网上办事大厅的预约模块（`site/reservation/*`）。
///
/// 与空间预约（`jsq-v`）是两套完全不同的东西，只是用户看来都叫「预约」：
/// 那边是场馆→空间类型→房间，时段以分钟数表示；这边是预约大厅→资源→时段格，
/// 时段是「日期 × 时段模板」的二维表，标识叫 `time_id`，跨日期复用。
library;

import 'dart:convert';
import 'dart:developer' show log;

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

/// 一处可预约的资源：一间会议室、一间面试间、一处成长空间。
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
    this.category,
    this.daysAhead,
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

  /// 资源的类别（`arr_hardware_name` 第一项），成长空间是「小型研讨室」「大型活动室」
  /// 「党建活动室」。服务端没给为空。
  final String? category;

  /// 可约的天数范围：今天起第几天到第几天（清单里 `json_allow_range.normal.range`）。
  /// 服务端没给为空。
  final (int, int)? daysAhead;

  factory ReserveResource.fromJson(Map<String, dynamic> json, int hallId) {
    final address = json['json_address'];
    String at(String key) =>
        address is Map ? '${address[key] ?? ''}'.trim() : '';
    // 类别只用来提示审批规则与排序，读不懂不该让整份清单失败：记一条日志，当作没给。
    final hardware = json['arr_hardware_name'];
    if (hardware != null && hardware is! List) {
      log('资源 ${json['id']} 的 arr_hardware_name 是 ${hardware.runtimeType}，不是数组：$hardware', name: 'reserve');
    }
    final category = hardware is List && hardware.isNotEmpty ? '${hardware.first}'.trim() : null;

    return ReserveResource(
      hallId: hallId,
      id: json['id'] as int,
      name: (json['name'] as String).trim(),
      campus: at('campus_name'),
      building: at('build_name'),
      address: at('detailed_address'),
      capacity: json['capacity'] as int,
      department: '${json['duty_depart_name'] ?? ''}'.trim(),
      category: category == null || category.isEmpty ? null : category,
      daysAhead: _rangeOf(json),
    );
  }

  /// 清单里的 `json_allow_range` 是 JSON 字符串（详情里是对象），两种都认；没给或给了
  /// 空的为空。给了却读不出范围也为空，只记一条日志：这个范围只用来提前说「还没开放」，
  /// 读不懂时照常去查时段格，格子自己会说哪天开放，不该让整份清单失败。
  static (int, int)? _rangeOf(Map<String, dynamic> json) {
    final raw = json['json_allow_range'];
    // 这个后端把空对象写成空数组，字符串里也一样。
    if (raw == null || raw == '' || raw == '[]' || (raw is List && raw.isEmpty)) return null;
    try {
      final decoded = raw is String ? jsonDecode(raw) : raw;
      if (decoded is! Map || decoded['normal'] is! Map) {
        throw FormatException('资源 ${json['id']} 的 json_allow_range 写法没见过：$raw');
      }
      return parseDayRange((decoded['normal'] as Map)['range'], json['id']);
    } on FormatException catch (error) {
      log('读不出资源 ${json['id']} 的可约范围，当作没给', name: 'reserve', error: error);
      return null;
    }
  }
}

/// `range` 是两项，数字或数字字符串混着来（实测 `[0, "13"]`）。
(int, int) parseDayRange(Object? range, Object? id) {
  if (range is! List || range.length != 2) throw FormatException('资源 $id 的可约范围写法没见过：$range');
  final a = int.tryParse('${range[0]}');
  final b = int.tryParse('${range[1]}');
  if (a == null || b == null) throw FormatException('资源 $id 的可约范围写法没见过：$range');
  return (a, b);
}

/// 约下以后怎样才算数。
enum ReserveApproval {
  /// 约下即成，不用交表。
  none,

  /// 备案制：约下后交申请表备案，不用等审批。
  filing,

  /// 审批制：约下后交申请表，审批通过才算约成。
  approval,
}

/// 按资源详情与类别认出约下后怎样才算数。
///
/// 先看要交的表：没有就是约下即成；表名里写着「审批」「备案」按表名。表名为空（实测
/// 237、266 的 `rule.related` 是空数组，只有 `related_id`）或两样都没写时按类别：
/// 小型研讨室是备案制，其余都按审批制（2026-12-02 读成长空间 34 间，大型活动室与党建
/// 活动室都挂审批制的表）。
ReserveApproval approvalOf(ReserveResourceDetail detail, String? category) {
  if (detail.relatedMatterId == null) return ReserveApproval.none;
  final name = detail.relatedMatterName ?? '';
  if (name.contains('审批')) return ReserveApproval.approval;
  if (name.contains('备案')) return ReserveApproval.filing;
  return category == '小型研讨室' ? ReserveApproval.filing : ReserveApproval.approval;
}

/// 一处资源的详情（`resource-info`），决定预约这一页要填什么、能不能在应用内约。
///
/// 字段含义取自网页 `reserveDetail.confirm` 与模板（2026-11-29 读）。
class ReserveResourceDetail {
  const ReserveResourceDetail({
    required this.id,
    required this.name,
    required this.campus,
    required this.building,
    required this.address,
    required this.capacity,
    required this.notice,
    required this.subType,
    required this.needsReason,
    required this.needsTeamSize,
    required this.needsCaptcha,
    required this.rangeType,
    required this.daysAhead,
    required this.slotLimit,
    required this.relatedMatterId,
    required this.relatedMatterName,
  });

  final int id;
  final String name;
  final String campus;
  final String building;
  final String address;
  final int capacity;

  /// 预约须知（`is_notice` 为 1 时的 `notice_text`，网页进页就弹）；没有为空串。
  final String notice;

  /// 预约方式（`sub_type`）：0 按时段格选；2 子资源、4 自由起止时间，本应用不做。
  final int subType;

  /// 要填理由（`show_reason`）、团队人数（`is_group`）、验证码（`is_verify`）。
  final bool needsReason;
  final bool needsTeamSize;
  final bool needsCaptcha;

  /// 可约范围的单位（`json_allow_range.normal.type`），只见过 `d`（天）。
  final String rangeType;

  /// 可约的天数范围：今天起第几天到第几天（`range`），如 0–13。
  final (int, int) daysAhead;

  /// 一次最多约几格（`single`，启用时）；不限为 null。
  final int? slotLimit;

  /// 约好后还要填的申请表（`json_advanced_rule` 模式 1 的 `related_id`），如「一站式
  /// 学生社区空间预约申请表」；不用填为 null。
  final int? relatedMatterId;
  final String? relatedMatterName;

  /// 应用内约不了的原因；空表示能约。约不了的交给网页。
  List<String> get webOnlyReasons => [
        if (subType != 0) '预约方式 $subType',
        if (needsReason) '要填理由',
        if (needsTeamSize) '要填团队人数',
        if (needsCaptcha) '要填验证码',
        if (rangeType != 'd') '可约范围按 $rangeType 计',
      ];

  factory ReserveResourceDetail.fromJson(Map<String, dynamic> json) {
    // 详情里的地址与清单（`list-page`）写法不同：`{text, campus:{name}, build:{name},
    // details}`，清单是平铺的 `campus_name` 等。
    final address = json['json_address'];
    if (address is! Map || address['campus'] is! Map || address['build'] is! Map) {
      throw FormatException('资源 ${json['id']} 的地址写法没见过：$address');
    }
    final normal = ((json['json_allow_range'] as Map)['normal'] as Map).cast<String, dynamic>();
    final range = normal['range'] as List;
    final single = normal['single'];
    final advanced = json['json_advanced_rule'];
    final rule = advanced is Map && '${advanced['mode']}' == '1' ? advanced['rule'] : null;
    final relatedId = rule is Map ? int.tryParse('${rule['related_id'] ?? ''}') : null;
    final related = rule is Map && rule['related'] is List
        ? [for (final r in rule['related'] as List) if ('${(r as Map)['id']}' == '$relatedId') '${r['name']}'.trim()]
        : const <String>[];
    return ReserveResourceDetail(
      id: json['id'] as int,
      name: (json['name'] as String).trim(),
      campus: '${(address['campus'] as Map)['name'] ?? ''}'.trim(),
      building: '${(address['build'] as Map)['name'] ?? ''}'.trim(),
      address: '${address['details'] ?? ''}'.trim(),
      capacity: json['capacity'] as int,
      notice: '${json['is_notice']}' == '1' ? '${json['notice_text'] ?? ''}'.trim() : '',
      subType: json['sub_type'] as int,
      needsReason: '${json['show_reason']}' == '1',
      needsTeamSize: '${json['is_group']}' == '1',
      needsCaptcha: '${json['is_verify']}' == '1',
      rangeType: '${normal['type']}',
      daysAhead: parseDayRange(range, json['id']),
      slotLimit: single is Map && '${single['is_enable']}' == '1' ? int.tryParse('${single['number']}') : null,
      relatedMatterId: relatedId,
      relatedMatterName: related.firstOrNull,
    );
  }
}

/// 下单的结果（`launch`）。时间冲突等拒绝以 [ReserveRejected] 抛出。
sealed class ReserveBooked {
  const ReserveBooked();
}

/// 约好了，不用再填什么。
class ReserveDone extends ReserveBooked {
  const ReserveDone();
}

/// 约好了，还要填一张申请表才算数：网页随即打开关联事项的发起页，网址带上预约号
/// （`reserve_id`），表单里的数据源凭它取回资源、时段。
class ReserveNeedsApplication extends ReserveBooked {
  const ReserveNeedsApplication(this.appointmentId);

  final int appointmentId;
}

/// 这次没约：所选的资源里有一条约了还没填申请表的，要先去填完或取消（`jump_list`）。
class ReservePendingApplication extends ReserveBooked {
  const ReservePendingApplication();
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

  /// 余量与总量。面试间这类资源总量是 1，成长空间可能大于 1。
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
    this.periods = const [],
  });

  /// 取消时要用的标识（服务端字段名是 `appointment_id`）。
  final int id;

  final int resourceId;
  final String resourceName;

  /// 详细地点，服务端给好的一句话。
  final String address;

  /// 约的是哪些时段，写成一句话，如「12月5日 21:00-23:00」。服务端的 `period_text`
  /// 是字符串时照抄；是对象（日期 → `{sub_name, date, text: [时段…]}`）时由 [periods]
  /// 拼成。
  final String periodText;

  /// 逐段的日期与起止，相邻时段已合并，按时间先后。服务端只给了一句话时为空。
  final List<ReservePeriod> periods;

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
  ///
  /// `period_text` 实测（2026-12-02）是对象：日期 → `{sub_name, date, text: [时段…]}`，
  /// 键、`date`、`text` 每项前后都可能带空格与 `\r\n`（真机回包的键是「 2026-12-05\r\n」）；
  /// 旧的记录是一句话。空的写成 `[]`（这个后端把空对象都写成空数组）或空串、null。
  ///
  /// 其余形状读不出时不抛：一条读不懂的时段不该让整份预约记录或整个工具失败。这时
  /// [periods] 为空、不去猜日期与起止，[periodText] 是把能读到的文字原样拼起来，人看了
  /// 自己判断；同时记一条日志。
  factory ReserveOrder.fromJson(Map<String, dynamic> json) {
    final raw = json['period_text'];
    final (periods, periodText) = _readPeriodText(raw, json['id']);
    return ReserveOrder(
      id: json['id'] as int,
      resourceId: json['resource_id'] as int,
      resourceName: '${json['resource_name'] ?? ''}'.trim(),
      address: '${json['resource_address'] ?? ''}'.trim(),
      periodText: periodText,
      periods: periods,
      statusText: '${json['status_name'] ?? ''}'.trim(),
      cancellable: json['is_cancle'] == 1 || json['is_cancel'] == 1,
    );
  }

  /// 读 `period_text`，给出逐段的时段与显示用的那句话。读不懂的退回原文拼接，见 [fromJson]。
  static (List<ReservePeriod>, String) _readPeriodText(Object? raw, Object? id) {
    switch (raw) {
      case null || List(isEmpty: true):
        return (const [], '');
      case String():
        return (const [], raw.trim());
      case Map():
        try {
          final periods = parsePeriods(raw, id);
          return (periods, periods.map((p) => p.text).join('、'));
        } on FormatException catch (error) {
          log('预约 $id 的时段读不懂，照原文显示', name: 'reserve', error: error);
        }
      default:
        log('预约 $id 的 period_text 写法没见过，照原文显示：$raw', name: 'reserve');
    }
    return (const [], _plainText(raw));
  }

  /// 把读不懂的 `period_text` 里的文字按出现顺序拼起来，各段去掉首尾空白，空的与重复的
  /// 不要（对象形的键和 `date` 是同一个日期）。最外层的键是日期要留着，里层的键是
  /// `sub_name`、`text` 这类字段名，不要。
  static String _plainText(Object? raw) {
    final pieces = <String>{};
    void collect(Object? node, {bool keys = false}) {
      switch (node) {
        case Map():
          for (final MapEntry(:key, :value) in node.entries) {
            if (keys) collect(key);
            collect(value);
          }
        case List():
          node.forEach(collect);
        case null:
          break;
        default:
          final text = '$node'.trim();
          if (text.isNotEmpty) pieces.add(text);
      }
    }

    collect(raw, keys: true);
    return pieces.join(' ');
  }

  /// 对象形的 `period_text`：日期升序，每天的时段按起点排好，首尾相接的合成一段。
  ///
  /// 键、`date`、`text` 每项先去掉首尾空白（`\r\n`、全角空格都算）；日期取值里的 `date`，
  /// 没有或读不出再用键。仍读不出就抛 [FormatException]，由 [fromJson] 退回原文。
  static List<ReservePeriod> parsePeriods(Map<dynamic, dynamic> raw, Object? id) {
    final days = <(DateTime, List<(Duration, Duration)>)>[];
    for (final MapEntry(key: day, value: entry) in raw.entries) {
      final date = entry is Map ? _dateOf(entry['date']) ?? _dateOf(day) : null;
      if (date == null || entry is! Map || entry['text'] is! List) {
        throw FormatException('预约 $id 的 period_text 里「$day」写法没见过：$entry');
      }
      days.add((date, [
        for (final t in entry['text'] as List)
          if ('$t'.trim() case final label when label.isNotEmpty) parseSlotLabel(label),
      ]));
    }
    days.sort((a, b) => a.$1.compareTo(b.$1));

    final out = <ReservePeriod>[];
    for (final (date, spans) in days) {
      spans.sort((a, b) => a.$1.compareTo(b.$1));
      final merged = <ReservePeriod>[];
      for (final (from, to) in spans) {
        if (merged.isNotEmpty && merged.last.to == from) {
          merged.last = ReservePeriod(date: date, from: merged.last.from, to: to);
        } else {
          merged.add(ReservePeriod(date: date, from: from, to: to));
        }
      }
      out.addAll(merged);
    }
    return out;
  }

  static DateTime? _dateOf(Object? text) => text == null ? null : DateTime.tryParse('$text'.trim());
}

/// 一条预约里连着的一段：哪天、从几点到几点（距零点）。
class ReservePeriod {
  const ReservePeriod({required this.date, required this.from, required this.to});

  final DateTime date;
  final Duration from;
  final Duration to;

  /// 「12月5日 21:00-23:00」。
  String get text => '${date.month}月${date.day}日 ${_hm(from)}-${_hm(to)}';

  static String _hm(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}';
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
  String toString() => message.isEmpty ? 'ReserveRejected(e=$code)' : message;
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
