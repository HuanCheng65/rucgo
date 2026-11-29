/// 体育场馆预约（cgyy，创高智联「智慧场馆」）。
///
/// 与另外两套「预约」的形状都不一样，别照搬：
///
/// - 空间预约（`jsq-v`）：场馆 → 空间类型 → 房间，时段是分钟数。
/// - 办事大厅（`reservation`）：预约大厅 → 资源 → 时段格，一张「日期 × 时段模板」表。
/// - 这里：场馆 → 场地 → **一张「场地 × 时段」的二维表**。一个「场地」（如主馆羽毛球）
///   底下有若干片「空间」（10 片球场），横轴是当天的十几个时段。
///
/// **钱不走这条路。**41 个场地全部 `isTimePay = 0`、`isFee` 为空，单元格里
/// `orderFee`／`payType`／`feeRuleMap` 也都是 null。要花钱的两种都在流程之外：六处
/// 场地要先买会员卡（[SportsSite.needsMemberCard]），二十六处是现场售票处付
/// （[SportsSite.offlineTicket]）。因此这里不建模任何支付。
library;

/// 一处场馆，如世纪馆、游泳馆。
class SportsVenue {
  const SportsVenue({
    required this.id,
    required this.name,
    required this.sites,
  });

  final int id;
  final String name;
  final List<SportsSite> sites;
}

/// 一个可约的场地，如「主馆羽毛球」「泳池」。
class SportsSite {
  const SportsSite({
    required this.id,
    required this.name,
    required this.venueId,
    required this.venueName,
    required this.campusName,
    required this.sportName,
    required this.bookable,
    required this.needsMemberCard,
    required this.offlineTicket,
    required this.advanceDays,
  });

  /// 场地标识。
  ///
  /// **取的是 `id`，不是 `siteId`。**这个接口里每一条的 `siteId` 都是 null，而
  /// `id` 才是后面 `day/info` 要的那个 `venueSiteId`。名字长得像的那个是空的。
  final int id;

  final String name;
  final int venueId;
  final String venueName;
  final String campusName;

  /// 运动项目名，服务端给好的（羽毛球、游泳……）。没有归类的场地是空串。
  final String sportName;

  /// 这个场地开不开放预约。41 个场地里有 15 个是 0，多为室外场地与更衣室。
  final bool bookable;

  /// 要先买会员卡才能约。六处如此：健身房、普拉提大器械、精品瑜伽课、更衣室、
  /// 泳池、拳道馆健身房。
  ///
  /// **本客户端不做买卡**——那是真的付款，带支付密码与卡号。没卡的人下单会被服务端
  /// 拒绝，把它那句话原样给用户看即可。
  final bool needsMemberCard;

  /// 到现场售票处付费。二十六处如此。它只是下单时回传的一个标记，不是支付动作。
  final bool offlineTicket;

  /// 最多可提前几天约。服务端给 null 表示没有这条限制。
  final int? advanceDays;

  factory SportsSite.fromJson(Map<String, dynamic> json) => SportsSite(
        id: json['id'] as int,
        name: '${json['siteName'] ?? ''}'.trim(),
        venueId: json['venueId'] as int,
        venueName: '${json['venueName'] ?? ''}'.trim(),
        campusName: '${json['campusName'] ?? ''}'.trim(),
        sportName: '${json['sportName'] ?? ''}'.trim(),
        bookable: json['isSupportReservation'] == 1,
        needsMemberCard: json['isVip'] == 1,
        offlineTicket: json['isOfflineTicket'] == 1,
        advanceDays: json['advanceDay'] as int?,
      );
}

/// 一个时段的定义，如 08:00–09:00。当天所有场地共用同一批时段。
class SportsSlot {
  const SportsSlot({
    required this.id,
    required this.from,
    required this.to,
    required this.label,
  });

  /// 时段标识。**它同时是单元格在每一行里的键名**，见 [SportsSpace.fromJson]。
  final int id;

  /// 从零点起算的起止时刻。
  final Duration from;
  final Duration to;

  /// 服务端给的原文，形如 `08:00`–`09:00` 拼起来。
  final String label;

  factory SportsSlot.fromJson(Map<String, dynamic> json) {
    final begin = '${json['beginTime']}'.trim();
    final end = '${json['endTime']}'.trim();
    return SportsSlot(
      id: json['id'] as int,
      from: parseClock(begin),
      to: parseClock(end),
      label: '$begin-$end',
    );
  }
}

/// 把 `08:00` 解析成从零点起算的时刻。
///
/// 读不出来直接抛，不给默认值：时段读错一位，人就会在错误的时间去。
Duration parseClock(String text) {
  final bits = text.split(':');
  final hour = bits.length >= 2 ? int.tryParse(bits[0]) : null;
  final minute = bits.length >= 2 ? int.tryParse(bits[1]) : null;
  if (hour == null || minute == null) {
    throw FormatException('「$text」不是 HH:mm 形式的时刻');
  }
  return Duration(hours: hour, minutes: minute);
}

/// 一片空间在某个时段上的格子。
class SportsCell {
  const SportsCell({
    required this.slotId,
    required this.status,
    required this.alreadyNum,
    required this.takenUp,
  });

  final int slotId;

  /// 服务端的状态。取自前端的 `RESERVATION_STATUS`：
  /// **1 空闲、2 已停用、3 预约中、4 已约满**。
  ///
  /// 原值留着不折成布尔：见过的只有这四个，别的取值没见过，而凭空补一张映射表，
  /// 猜错就是把不能约的说成能约。
  final int status;

  /// 这一格已经被约掉几份。可约与否要拿它跟 [SportsDay.totalPerSlot] 比。
  final int alreadyNum;

  /// 被管理员占用（如赛事、维修）。
  final bool takenUp;

  /// 空闲状态的取值。
  static const free = 1;

  factory SportsCell.fromJson(int slotId, Map<String, dynamic> json) =>
      SportsCell(
        slotId: slotId,
        status: json['reservationStatus'] as int,
        alreadyNum: json['alreadyNum'] as int? ?? 0,
        takenUp: json['takeUp'] == true,
      );
}

/// 一片空间，即场地底下的一片球场／泳道。
class SportsSpace {
  const SportsSpace({
    required this.id,
    required this.name,
    required this.cells,
  });

  final int id;
  final String name;

  /// 按时段标识索引的格子。服务端可能不给全，取不到就是那个时段没有这一格。
  final Map<int, SportsCell> cells;

  /// 除时段之外，行上还有这些字段。识别单元格时要避开它们。
  ///
  /// **不能靠「键名是数字」来分。**那样一旦服务端加一个数字键名的普通字段就会被
  /// 当成时段。以 `spaceTimeInfo` 给出的那批标识为准，多出来的一律不认。
  factory SportsSpace.fromJson(
    Map<String, dynamic> json,
    Iterable<int> slotIds,
  ) {
    final cells = <int, SportsCell>{};
    for (final slotId in slotIds) {
      final cell = json['$slotId'];
      if (cell is Map<String, dynamic>) {
        cells[slotId] = SportsCell.fromJson(slotId, cell);
      }
    }

    return SportsSpace(
      id: json['id'] as int,
      name: '${json['spaceName'] ?? ''}'.trim(),
      cells: cells,
    );
  }
}

/// 某个场地在某一天的整张表。
class SportsDay {
  const SportsDay({
    required this.date,
    required this.slots,
    required this.spaces,
    required this.totalPerSlot,
    required this.advanceDays,
    required this.token,
  });

  final DateTime date;

  /// 横轴：当天的时段，按起始时刻升序。
  final List<SportsSlot> slots;

  /// 纵轴：各片空间。
  final List<SportsSpace> spaces;

  /// 一格最多能被约几份。判断可约要用它，见 [isBookable]。
  final int totalPerSlot;

  /// 最多可提前几天约。
  final int advanceDays;

  /// 下单时要原样回传的一次性令牌。
  ///
  /// 前端 `submit` 里就是 `n.token = this.orderToken`，而 `orderToken` 来自这张表。
  /// 不带它下单会被拒。
  final String token;

  /// 这一格能不能约。
  ///
  /// **判据照抄网页，一个字没改**：
  /// `s.reservationStatus === RESERVATION_STATUS.FREE && s.alreadyNum < reservationTotalNum`。
  /// 只看状态会把已经约满的格子说成可约——一格允许多人时，约满之后状态仍是空闲。
  bool isBookable(SportsCell cell) =>
      cell.status == SportsCell.free && cell.alreadyNum < totalPerSlot;

  /// 从 `day/info` 的 `data` 装配整张表。[day] 是所问的那一天，形如 `2026-09-03`。
  factory SportsDay.fromJson(Map<String, dynamic> data, String day) {
    final times = data['spaceTimeInfo'];
    if (times is! List) {
      throw FormatException('时段表的 spaceTimeInfo 是 ${times.runtimeType}，不是数组');
    }
    // 服务端给的时段不保证有序，而时间轴读起来必须是顺的。
    final slots = [
      for (final slot in times)
        SportsSlot.fromJson(slot as Map<String, dynamic>),
    ]..sort((a, b) => a.from.compareTo(b.from));

    // 按日期分组，一次只问一天。取不到那一天不是「当天没有场地」——那是接口的
    // 形状变了，要响亮地失败，而不是交出一张空表让界面显示「今天约满了」。
    final byDate = data['reservationDateSpaceInfo'];
    if (byDate is! Map) {
      throw FormatException(
          '时段表的 reservationDateSpaceInfo 是 ${byDate.runtimeType}，不是对象');
    }
    final rows = byDate[day];
    if (rows is! List) {
      throw FormatException('时段表里没有 $day 这一天，只有 ${byDate.keys.toList()}');
    }

    final slotIds = [for (final slot in slots) slot.id];
    return SportsDay(
      date: DateTime.parse(day),
      slots: slots,
      spaces: [
        for (final row in rows)
          SportsSpace.fromJson(row as Map<String, dynamic>, slotIds),
      ],
      totalPerSlot: data['reservationTotalNum'] as int,
      advanceDays: data['advanceReservationDays'] as int,
      token: '${data['token'] ?? ''}',
    );
  }
}

/// 智慧场馆明确拒绝了这次请求。
///
/// 服务端把话说清楚了，那句话要原样给用户看，不该被收成一句「操作失败」。没买会员
/// 卡、超出可约天数、超出次数上限，都靠这句话说明。
class SportsRejected implements Exception {
  const SportsRejected({required this.message, required this.code});

  final String message;

  /// 服务端的 `code`。200 之外都算拒绝。
  final int code;

  @override
  String toString() => message.isEmpty ? 'SportsRejected(code=$code)' : message;
}

/// 解析 `{code, message, data}` 信封，取出 `data`。
///
/// **HTTP 状态码永远是 200**，成败只看 `code`。会话失效（406／408／带 `toLogin`
/// 的 401）在更外层由 [RemoteSystem.isUnauthenticated] 拦掉，走到这里的就是业务上
/// 的拒绝。
Object? parseSportsEnvelope(Map<String, dynamic> body) {
  final code = body['code'];
  if (code != 200) {
    throw SportsRejected(
      message: '${body['message'] ?? ''}'.trim(),
      code: code is int ? code : -1,
    );
  }
  return body['data'];
}

/// 解析 `data` 是对象的接口。
Map<String, dynamic> sportsObject(Map<String, dynamic> body) {
  final data = parseSportsEnvelope(body);
  return data is Map<String, dynamic>
      ? data
      : throw FormatException('预期是对象，实际是 ${data.runtimeType}');
}
