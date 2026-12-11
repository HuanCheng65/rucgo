/// 高德 Web 服务：输入提示、周边搜索、静态地图。Key 由用户在设置里自己填（Web 服务类型）。
///
/// 高德有官方的远程 MCP（mcp.amap.com），2026-12-11 在 Echo 电脑上实测过：文字搜索
/// 不给坐标、要逐个查详情，工具说明里夹着写给模型的指令，也搜不到教学楼和校门。所以
/// 这里直接调 REST：v3 输入提示能搜到教学楼、校门，v5 周边搜索一次就带坐标和电话。
library;

import 'package:dio/dio.dart';

import '../../net/request_log.dart';
import 'campus_places.dart';

/// 高德回了 status 0。[info] 是高德的原话（INVALID_USER_KEY 这类），[code] 是 infocode。
class AmapError implements Exception {
  const AmapError(this.info, this.code);

  final String info;
  final String code;

  /// 写给模型和用户的一句话。
  String get reason => switch (code) {
        '10001' => '高德 Key 不对（$info）',
        '10003' || '10044' => '这个高德 Key 今天的调用次数用完了（$info）',
        '10004' || '10014' || '10019' || '10020' || '10021' => '调用太频繁，被高德限流了（$info）',
        '10009' => '这个 Key 不是「Web 服务」类型（$info）',
        '10002' || '10005' || '10006' || '10007' || '10008' || '10010' || '10011' || '10012' || '10013' =>
          '这个高德 Key 用不了这项服务（$info）',
        _ => '高德拒绝了请求：$info（$code）',
      };

  @override
  String toString() => 'AmapError($code $info)';
}

/// 高德搜到的一处。
class AmapPlace {
  const AmapPlace({
    required this.id,
    required this.name,
    required this.location,
    this.address,
    this.type,
    this.tel,
    this.openToday,
    this.distance,
  });

  final String id;
  final String name;
  final LngLat location;
  final String? address;

  /// 高德的分类，取最细一级（「打印店」「便利店」）。
  final String? type;
  final String? tel;

  /// 今天的营业时间，高德给了才有。
  final String? openToday;

  /// 周边搜索时离中心的距离，米。
  final int? distance;
}

class AmapClient {
  AmapClient(this.key, {Dio? dio})
      : _dio = dio ??
            (Dio(BaseOptions(
              baseUrl: 'https://restapi.amap.com',
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 10),
            ))
              ..interceptors.add(RequestLogInterceptor(requestLog)));

  final String key;
  final Dio _dio;

  /// 输入提示（v3/assistant/inputtips）：教学楼、校门这类关键字搜索搜不到的也有。按
  /// [near] 排先后，只在北京。没有坐标的（公交线路、只是一个词）去掉。
  Future<List<AmapPlace>> inputTips(String keywords, {required LngLat near}) async {
    final json = await _get('/v3/assistant/inputtips', {
      'keywords': keywords,
      'location': near.text,
      'city': '110000',
      'citylimit': 'true',
      'datatype': 'poi',
    });
    return [
      for (final tip in json['tips'] as List<dynamic>? ?? const [])
        if (tip is Map<String, dynamic>)
          if (LngLat.parse(tip['location']) case final at?)
            AmapPlace(
              id: _text(tip['id']) ?? '',
              name: _text(tip['name']) ?? '',
              location: at,
              address: _text(tip['address']),
              type: _type(tip['type']),
            ),
    ];
  }

  /// 周边搜索（v5/place/around）：[center] 周围 [radius] 米内的 [keywords]，由近到远。
  Future<List<AmapPlace>> around(String keywords, {required LngLat center, int radius = 1000}) async {
    final json = await _get('/v5/place/around', {
      'keywords': keywords,
      'location': center.text,
      'radius': '$radius',
      'sortrule': 'distance',
      'page_size': '10',
      'show_fields': 'business',
    });
    return [
      for (final poi in json['pois'] as List<dynamic>? ?? const [])
        if (poi is Map<String, dynamic>)
          if (LngLat.parse(poi['location']) case final at?)
            AmapPlace(
              id: _text(poi['id']) ?? '',
              name: _text(poi['name']) ?? '',
              location: at,
              address: _text(poi['address']),
              type: _type(poi['type']),
              tel: switch (poi['business']) {
                final Map<String, dynamic> b => _text(b['tel'])?.split(';').first,
                _ => null,
              },
              openToday: switch (poi['business']) {
                final Map<String, dynamic> b => _text(b['opentime_today']),
                _ => null,
              },
              distance: int.tryParse(_text(poi['distance']) ?? ''),
            ),
    ];
  }

  /// 测试连接：用输入提示搜一次「中国人民大学」。Key 不对抛 [AmapError]。
  Future<void> check() => inputTips('中国人民大学', near: const LngLat(116.3105, 39.9705));

  Future<Map<String, dynamic>> _get(String path, Map<String, String> query) async {
    final response = await _dio.get<dynamic>(path, queryParameters: {...query, 'key': key});
    final json = response.data;
    if (json is! Map<String, dynamic>) throw FormatException('高德 $path 回的不是 JSON 对象');
    if ('${json['status']}' != '1') throw AmapError(_text(json['info']) ?? '', _text(json['infocode']) ?? '');
    return json;
  }

  /// 高德没值时给空数组 `[]`，有值时给字符串。
  static String? _text(Object? value) => switch (value) {
        final String s when s.trim().isNotEmpty => s.trim(),
        final num n => '$n',
        _ => null,
      };

  /// 「生活服务;生活服务场所;打印店」取最后一级。
  static String? _type(Object? value) => _text(value)?.split('|').first.split(';').last;
}

/// 静态地图（v3/staticmap）：以 [center] 为中心、宽高 [width]×[height]（逻辑像素，两倍
/// 图）的一张图。不带标记：卡片上自己在正中画一个，跟着 App 的样式。
Uri amapStaticMap(String key, LngLat center, {int width = 400, int height = 200, int zoom = 17}) =>
    Uri.https('restapi.amap.com', '/v3/staticmap', {
      'location': center.text,
      'zoom': '$zoom',
      'size': '$width*$height',
      'scale': '2',
      'key': key,
    });

/// 高德的路线页：终点是 [to]，起点是手机当前位置，默认步行（校内多是走路）。页面上
/// 能换出行方式、一键开始导航。装了高德 App 时 [amapAppRoute] 直接拉起；没装开这个网页。
Uri amapRoute(LngLat to, String name) => Uri.https('uri.amap.com', '/navigation', {
      'to': '${to.text},$name',
      'mode': 'walk',
      'coordinate': 'gaode',
      'callnative': '1',
      'src': 'RUCGo',
    });

/// 拉起高德 App 的路线规划（安卓）。只开 App 不定位的 androidamap://viewMap 新版高德不
/// 认参数（2026-12-11 Echo 真机），改用 amapuri://route/plan，不给起点就从当前位置出发；
/// t=2 是步行，dev=0 表示坐标已是高德坐标。
Uri amapAppRoute(LngLat to, String name) => Uri(scheme: 'amapuri', host: 'route', path: '/plan/', queryParameters: {
      'sourceApplication': 'RUCGo',
      'dlat': '${to.lat}',
      'dlon': '${to.lng}',
      'dname': name,
      'dev': '0',
      't': '2',
    });
