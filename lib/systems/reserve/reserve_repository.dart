import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'reserve.dart';

/// 网上办事大厅预约模块的数据接口。
///
/// 接口都在 `https://service.ruc.edu.cn/site/reservation/` 下，**不带 `/v2`**——
/// 那只是前端的路由前缀。鉴权是 Cookie，会话由 [serviceHallSystem] 那边的重定向
/// 链自己建立。
class ReserveRepository {
  ReserveRepository(this._sessions);

  final SessionManager _sessions;

  static final _base =
      Uri.parse('https://service.ruc.edu.cn/site/reservation/');

  /// 某个预约大厅自身的信息，用来判断它还在不在用。
  ///
  /// **大厅没有清单接口，也不能从服务目录里认。**目录里只剩一条指向
  /// `/v2/reserve/hallView?id=3` 的条目，而那个大厅的 `status` 是 2（已下线）；
  /// 真正在用的五个（各学生社区一层楼一个）根本不在目录里。所以只能按标识逐个问，
  /// 由调用方给出要问哪些。
  Future<ReserveHall> hall(int id) async {
    final response = await _sessions.get(
      serviceHallSystem,
      _base.resolve('get-setting').replace(queryParameters: {
        'hall_id': '$id',
        'time': _ymd(DateTime.now()),
        'sort_type': 'hot',
      }),
    );

    final data = reserveObject(asJsonObject(response.data));
    final hall = data['hall'];
    if (hall is! Map<String, dynamic>) {
      throw FormatException('大厅信息里的 hall 是 ${hall.runtimeType}，不是对象');
    }
    return ReserveHall.fromJson(hall);
  }

  /// 某个大厅在某一天的资源清单。
  ///
  /// `page_size` 传 0 是网页自己的做法，服务端理解为不分页；实测面试间那个大厅
  /// 一次返回 46 条。
  Future<List<ReserveResource>> resources({
    required int hallId,
    required DateTime date,
  }) async {
    final response = await _sessions.get(
      serviceHallSystem,
      _base.resolve('list-page').replace(queryParameters: {
        'hall_id': '$hallId',
        'time': _ymd(date),
        'p': '1',
        'page_size': '0',
        'available_resources': '0',
      }),
    );

    final data = reserveObject(asJsonObject(response.data));
    final list = data['list'];
    if (list is! List) {
      throw FormatException('资源清单的 list 是 ${list.runtimeType}，不是数组');
    }
    return [
      for (final row in list)
        ReserveResource.fromJson(row as Map<String, dynamic>, hallId),
    ];
  }

  /// 一处资源在一段日期里的时段格。
  ///
  /// **一次取一段日期，不是一天。**服务端把「日期 × 时段模板」的整张表一起给，
  /// 界面上的日期选择因此不必每换一天就打一次接口。
  ///
  /// 返回按日期分组，日期升序；同一天内按起始时刻升序。服务端给的顺序没有保证，
  /// 而时间轴读起来必须是顺的。
  Future<Map<DateTime, List<ReserveSlot>>> availability({
    required int resourceId,
    required DateTime from,
    required DateTime to,
  }) async {
    final response = await _sessions.get(
      serviceHallSystem,
      _base.resolve('resource-info-margin').replace(queryParameters: {
        'resource_id': '$resourceId',
        'start_time': _ymd(from),
        'end_time': _ymd(to),
      }),
    );

    // `d` 的键是资源版本号之类的东西，一处资源只见过一个键；键名本身没有用到，
    // 把所有分组的格子并起来即可。
    final data = reserveObject(asJsonObject(response.data));
    final byDate = <DateTime, List<ReserveSlot>>{};
    for (final group in data.values) {
      if (group is! List) continue;
      for (final cell in group) {
        final slot = ReserveSlot.fromJson(cell as Map<String, dynamic>);
        (byDate[slot.date] ??= []).add(slot);
      }
    }

    for (final slots in byDate.values) {
      slots.sort((a, b) => a.from.compareTo(b.from));
    }
    return Map.fromEntries(
      byDate.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
  }

  /// 自己的预约记录。
  Future<List<ReserveOrder>> orders({int page = 1, int pageSize = 20}) async {
    final response = await _sessions.get(
      serviceHallSystem,
      _base.resolve('my-list').replace(queryParameters: {
        'p': '$page',
        'page_size': '$pageSize',
      }),
    );

    // 这个接口把行放在 `d.data` 下，而资源清单放在 `d.list` 下。逐接口写，别共用。
    final data = reserveObject(asJsonObject(response.data));
    final rows = data['data'];
    if (rows is! List) {
      throw FormatException('预约记录的 data 是 ${rows.runtimeType}，不是数组');
    }
    return [
      for (final row in rows) ReserveOrder.fromJson(row as Map<String, dynamic>),
    ];
  }

  /// 取消一条预约的全部时段。
  ///
  /// `type: 1` 是网页取消时传的值。还有一个按时段逐条取消的接口，本客户端不做——
  /// 那需要先把记录里的每个时段展开，而记录条目的字段形状还没有真实数据可依。
  Future<void> cancel(ReserveOrder order) async {
    final response = await _sessions.post(
      serviceHallSystem,
      _base.resolve('update-state'),
      {'appointment_id': order.id, 'type': 1},
    );
    parseReserveEnvelope(asJsonObject(response.data));
  }

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
