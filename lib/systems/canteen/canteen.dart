import 'package:dio/dio.dart';

import '../../net/request_log.dart';
import '../../net/traffic.dart';
import '../json.dart';

/// 食堂此刻有多少人在消费。
///
/// 数据来自校园卡里「食堂热度」那一页（cardview.ruc.edu.cn）。网页是从校园卡换一
/// 张令牌再打开的，但它背后的接口并不看令牌，也不认会话：不带任何凭据、在校外都
/// 取得到（2026-11-29 实测）。所以这里不走登录，直接取。
class CanteenRepository {
  CanteenRepository([Dio? dio])
    : _dio =
          dio ??
          (Dio(
            BaseOptions(
              baseUrl: 'https://cardview.ruc.edu.cn/ddsPhoneApi',
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
            ),
          )..httpClientAdapter = MeteredAdapter(TrafficUse.school))
      ..interceptors.add(RequestLogInterceptor(requestLog));

  final Dio _dio;

  /// 关闭底层连接池。
  void close() => _dio.close();

  /// [campus] 的食堂。
  Future<CanteenBoard> canteens(Campus campus) async => CanteenBoard.fromJson(
    await _post('/canteen/realtime/overview', {'campus': campus.query}),
  );

  /// [canteen] 各层的人数。
  Future<CanteenBoard> floors(String canteen) async => CanteenBoard.fromJson(
    await _post('/canteen/realtime/detail', {'canteenName': canteen}),
  );

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, Object?> body,
  ) async {
    final json = asJsonObject(
      (await _dio.post<dynamic>(path, data: body)).data,
    );
    if (json['code'] != 200) {
      throw FormatException(
        '食堂热度 $path 回 code ${json['code']}：${json['message']}',
      );
    }
    final data = json['data'];
    if (data is! Map<String, dynamic>) {
      throw FormatException('食堂热度 $path 的 data：${describeJsonShape(json)}');
    }
    return data;
  }
}

/// 一次统计：统计窗口与各处的人数。食堂一览与某个食堂的各层是同一种形状。
class CanteenBoard {
  const CanteenBoard({
    required this.windowStart,
    required this.windowEnd,
    required this.updatedAt,
    required this.places,
  });

  /// 读 `overview` 或 `detail` 的 `data`：前者每项是食堂（`canteenName`），后者每项
  /// 是楼层（`floorName`）。
  factory CanteenBoard.fromJson(Map<String, dynamic> data) {
    final list = data['list'];
    if (list is! List) {
      throw FormatException('食堂热度没有 list：${describeJsonShape(data)}');
    }
    return CanteenBoard(
      windowStart: '${data['windowStart']}',
      windowEnd: '${data['windowEnd']}',
      updatedAt: DateTime.parse('${data['updateTime']}'),
      places: [
        for (final item in list)
          CanteenPlace.fromJson(item as Map<String, dynamic>),
      ],
    );
  }

  /// 统计窗口，形如 `14:20`、`14:50`。人数是这半小时里刷卡消费的人。
  final String windowStart;
  final String windowEnd;
  final DateTime updatedAt;
  final List<CanteenPlace> places;
}

/// 一个食堂，或食堂的一层。
class CanteenPlace {
  const CanteenPlace({
    required this.name,
    required this.current,
    required this.peak,
  });

  factory CanteenPlace.fromJson(Map<String, dynamic> json) {
    final name = json['canteenName'] ?? json['floorName'];
    final current = json['currentConsume'];
    final peak = json['historyPeak'];
    if (name is! String || current is! int || peak is! int) {
      throw FormatException('食堂热度的一项：${describeJsonShape(json)}');
    }
    return CanteenPlace(name: name, current: current, peak: peak);
  }

  final String name;

  /// 统计窗口里消费的人数。
  final int current;

  /// 历史最多时的人数。
  final int peak;

  /// 拥挤程度，照网页的分法：此刻人数占历史峰值不到三成算宽松，六成以下一般，
  /// 九成以下拥挤，再往上非常拥挤；没有峰值记录算宽松。接口另给的 `heat` 不用：
  /// 含义不明，还会大于 1。
  Crowding get crowding {
    if (peak == 0) return Crowding.relaxed;
    final ratio = current / peak;
    if (ratio < .3) return Crowding.relaxed;
    if (ratio < .6) return Crowding.moderate;
    if (ratio < .9) return Crowding.crowded;
    return Crowding.packed;
  }
}

enum Crowding { relaxed, moderate, crowded, packed }

/// 校区。取值是网页筛选框交给接口的原文。
enum Campus {
  zhongguancun('中关村校区'),
  tongzhou('通州校区');

  const Campus(this.query);

  final String query;
}
