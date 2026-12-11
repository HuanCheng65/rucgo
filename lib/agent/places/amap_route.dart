/// 高德的路线与天气返回读成 App 用的样子。只读，不发请求（请求在 [AmapClient]）。
///
/// 返回形状按 2026-12-11 在 Echo 电脑上取的真返回写（test/fixtures/amap/）：
/// - v5 步行时长在 path.cost.duration，骑行在 path.duration；骑行的 step_distance 是数字。
/// - v5 公交、步行段的 polyline 包了一层 {"polyline": "..."}；步行、骑行的 step 里是字符串。
/// - v5 地铁出入口在 departure_stop.entrance、arrival_stop.exit 里。
/// - 没值的字段高德常给 []，不是空串。
library;

import 'campus_places.dart';

/// 出行方式。[amapT] 是高德 App 路线页的 t 参数。
enum TravelMode {
  walk(2),
  bike(3),
  transit(1),
  drive(0);

  const TravelMode(this.amapT);

  final int amapT;
}

/// 一条步行、骑行或驾车路线。
class AmapPath {
  const AmapPath({required this.mode, required this.meters, required this.seconds, required this.points, this.steps = const []});

  final TravelMode mode;
  final int meters;
  final int seconds;

  /// 路线经过的点，画地图用。驾车只请求了费用，没有点。
  final List<LngLat> points;

  /// 每一步的说法（「沿谨勤路向南步行399米左转」）。
  final List<String> steps;
}

/// 公交（含地铁）的一个方案。
class TransitPlan {
  const TransitPlan({
    required this.seconds,
    required this.meters,
    required this.walkMeters,
    required this.legs,
    this.fee,
    this.night = false,
  });

  final int seconds;
  final int meters;
  final int walkMeters;

  /// 票价（元），高德没给为空。
  final String? fee;

  /// 夜班车方案。
  final bool night;
  final List<TransitLeg> legs;

  Iterable<RideLeg> get rides => legs.whereType<RideLeg>();

  /// 这个方案里最早收车的那一段的末班时刻（从上车站开出），都没给为空。
  String? get lastDeparture {
    String? last;
    for (final r in rides) {
      final t = r.lastAt;
      if (t != null && (last == null || t.compareTo(last) < 0)) last = t;
    }
    return last;
  }

  List<LngLat> get points => [for (final l in legs) ...l.points];
}

sealed class TransitLeg {
  const TransitLeg(this.points);

  final List<LngLat> points;
}

class WalkLeg extends TransitLeg {
  const WalkLeg({required this.meters, required this.seconds, required List<LngLat> points}) : super(points);

  final int meters;
  final int seconds;
}

/// 坐一段车。
class RideLeg extends TransitLeg {
  const RideLeg({
    required this.line,
    required this.subway,
    required this.from,
    required this.to,
    required this.stops,
    required this.seconds,
    required List<LngLat> points,
    this.toward,
    this.entrance,
    this.exit,
    this.firstAt,
    this.lastAt,
  }) : super(points);

  /// 线路名，去掉括号里的起讫站（「地铁4号线大兴线」「320路」）。
  final String line;

  /// 开往哪（括号里的终点站，「天宫院」）。
  final String? toward;
  final bool subway;
  final String from;
  final String to;

  /// 坐几站。
  final int stops;
  final int seconds;

  /// 地铁进站口、出站口（「A1西北口」）。
  final String? entrance;
  final String? exit;

  /// 上车站的首末班时刻（「05:13」「23:15」）。
  final String? firstAt;
  final String? lastAt;
}

/// 公交路线的全部方案与打车费。
class TransitRoute {
  const TransitRoute({required this.plans, this.taxiFee});

  final List<TransitPlan> plans;
  final String? taxiFee;
}

/// v5 步行、骑行、驾车的第一条路线。驾车另给打车费。
(AmapPath?, String?) parsePath(Map<String, dynamic> json, TravelMode mode) {
  final route = json['route'];
  if (route is! Map<String, dynamic>) return (null, null);
  final taxi = text(route['taxi_cost']);
  final path = (route['paths'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>().firstOrNull;
  if (path == null) return (null, taxi);
  final cost = path['cost'];
  final seconds = number(path['duration']) ?? (cost is Map<String, dynamic> ? number(cost['duration']) : null) ?? 0;
  final steps = (path['steps'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>().toList();
  return (
    AmapPath(
      mode: mode,
      meters: number(path['distance']) ?? 0,
      seconds: seconds,
      points: [for (final s in steps) ...polyline(s['polyline'])],
      steps: [for (final s in steps) ?text(s['instruction'])],
    ),
    taxi,
  );
}

/// v5 公交。
TransitRoute parseTransit(Map<String, dynamic> json) {
  final route = json['route'];
  if (route is! Map<String, dynamic>) return const TransitRoute(plans: []);
  final cost = route['cost'];
  return TransitRoute(
    taxiFee: cost is Map<String, dynamic> ? text(cost['taxi_fee']) : null,
    plans: [
      for (final t in (route['transits'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
        _plan(t),
    ],
  );
}

TransitPlan _plan(Map<String, dynamic> t) {
  final cost = t['cost'] is Map<String, dynamic> ? t['cost'] as Map<String, dynamic> : const <String, dynamic>{};
  final legs = <TransitLeg>[];
  for (final seg in (t['segments'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>()) {
    if (seg['walking'] case final Map<String, dynamic> w) {
      final meters = number(w['distance']) ?? 0;
      if (meters > 0) {
        final c = w['cost'];
        legs.add(WalkLeg(
          meters: meters,
          seconds: c is Map<String, dynamic> ? number(c['duration']) ?? 0 : 0,
          points: [
            for (final s in (w['steps'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
              ...polyline(s['polyline']),
          ],
        ));
      }
    }
    if (seg['bus'] case final Map<String, dynamic> bus) {
      // 同一段高德可能给几条可换乘的线路，第一条是推荐的。
      final line = (bus['buslines'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>().firstOrNull;
      if (line != null) legs.add(_ride(line));
    }
  }
  return TransitPlan(
    seconds: number(cost['duration']) ?? 0,
    meters: number(t['distance']) ?? 0,
    walkMeters: number(t['walking_distance']) ?? 0,
    fee: _yuan(text(cost['transit_fee'])),
    night: text(t['nightflag']) == '1',
    legs: legs,
  );
}

RideLeg _ride(Map<String, dynamic> line) {
  final name = text(line['name']) ?? '';
  final bracket = name.indexOf('(');
  final short = bracket < 0 ? name : name.substring(0, bracket);
  final ends = bracket < 0 ? null : name.substring(bracket + 1).replaceAll(')', '').split('--');
  Map<String, dynamic> stop(Object? v) => v is Map<String, dynamic> ? v : const {};
  final from = stop(line['departure_stop']);
  final to = stop(line['arrival_stop']);
  final cost = line['cost'];
  return RideLeg(
    line: short,
    toward: ends != null && ends.length == 2 ? text(ends[1]) : null,
    subway: (text(line['type']) ?? '').contains('地铁'),
    from: text(from['name']) ?? '',
    to: text(to['name']) ?? '',
    stops: (number(line['via_num']) ?? 0) + 1,
    seconds: cost is Map<String, dynamic> ? number(cost['duration']) ?? 0 : number(line['duration']) ?? 0,
    points: polyline(line['polyline']),
    entrance: text(stop(from['entrance'])['name']),
    exit: text(stop(to['exit'])['name']),
    firstAt: _clock(text(line['station_start_time']) ?? text(line['start_time'])),
    lastAt: _clock(text(line['station_end_time']) ?? text(line['end_time'])),
  );
}

/// 「0513」写成「05:13」。
String? _clock(String? hhmm) =>
    hhmm == null || hhmm.length != 4 || int.tryParse(hhmm) == null ? null : '${hhmm.substring(0, 2)}:${hhmm.substring(2)}';

/// 「5.0」写成「5」，「4.5」不变。
String? _yuan(String? v) => v?.replaceFirst(RegExp(r'\.0+$'), '');

/// 天气：实况与几天的预报。
class AmapWeather {
  const AmapWeather({required this.area, required this.adcode, this.now, this.days = const [], this.reportedAt});

  /// 区县名（「海淀区」）。
  final String area;
  final String adcode;
  final WeatherNow? now;
  final List<WeatherDay> days;
  final String? reportedAt;
}

class WeatherNow {
  const WeatherNow({required this.weather, required this.temperature, this.humidity, this.windDirection, this.windPower});

  final String weather;
  final String temperature;
  final String? humidity;
  final String? windDirection;
  final String? windPower;
}

class WeatherDay {
  const WeatherDay({
    required this.date,
    required this.dayWeather,
    required this.nightWeather,
    required this.high,
    required this.low,
    this.dayWind,
    this.dayPower,
  });

  final DateTime date;
  final String dayWeather;
  final String nightWeather;
  final String high;
  final String low;
  final String? dayWind;
  final String? dayPower;
}

/// v3 天气：[base] 是实况（extensions=base），[all] 是预报（extensions=all）。
AmapWeather parseWeather(Map<String, dynamic>? base, Map<String, dynamic>? all) {
  final live = (base?['lives'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>().firstOrNull;
  final forecast = (all?['forecasts'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>().firstOrNull;
  return AmapWeather(
    area: text(live?['city']) ?? text(forecast?['city']) ?? '',
    adcode: text(live?['adcode']) ?? text(forecast?['adcode']) ?? '',
    reportedAt: text(live?['reporttime']) ?? text(forecast?['reporttime']),
    now: live == null
        ? null
        : WeatherNow(
            weather: text(live['weather']) ?? '',
            temperature: text(live['temperature']) ?? '',
            humidity: text(live['humidity']),
            windDirection: text(live['winddirection']),
            windPower: text(live['windpower']),
          ),
    days: [
      for (final c in (forecast?['casts'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
        if (DateTime.tryParse(text(c['date']) ?? '') case final date?)
          WeatherDay(
            date: date,
            dayWeather: text(c['dayweather']) ?? '',
            nightWeather: text(c['nightweather']) ?? '',
            high: text(c['daytemp']) ?? '',
            low: text(c['nighttemp']) ?? '',
            dayWind: text(c['daywind']),
            dayPower: text(c['daypower']),
          ),
    ],
  );
}

/// 高德没值时给空数组 `[]`，有值时给字符串，个别是数字。
String? text(Object? value) => switch (value) {
      final String s when s.trim().isNotEmpty => s.trim(),
      final num n => '$n',
      _ => null,
    };

int? number(Object? value) => switch (value) {
      final num n => n.round(),
      final String s => num.tryParse(s.trim())?.round(),
      _ => null,
    };

/// 「lng,lat;lng,lat」，v5 公交里包了一层 {"polyline": ...}。
List<LngLat> polyline(Object? value) {
  final raw = switch (value) {
    final String s => s,
    {'polyline': final String s} => s,
    _ => null,
  };
  if (raw == null) return const [];
  return [for (final p in raw.split(';')) ?LngLat.parse(p)];
}

/// 把一串点隔着取，最多 [max] 个（静态地图的地址有长度上限），首尾保留。
List<LngLat> thin(List<LngLat> points, {int max = 60}) {
  if (points.length <= max) return points;
  final step = (points.length - 1) / (max - 1);
  return [for (var i = 0; i < max; i++) points[(i * step).round()]];
}
