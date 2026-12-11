import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/amap.dart';
import 'package:rucgo/agent/places/amap_route.dart';
import 'package:rucgo/agent/places/campus_places.dart';
import 'package:rucgo/agent/places/location.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/route_plan.dart';
import 'package:rucgo/agent/tools/weather.dart';
import 'package:rucgo/agent/views.dart';

import 'fake_data.dart';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/fixtures/amap/$name.json').readAsStringSync()) as Map<String, dynamic>;

/// 假的高德：按路径回 fixtures 里的真返回，记下请求过的地址。
class _Amap implements HttpClientAdapter {
  final requested = <Uri>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final url = options.uri;
    requested.add(url);
    final body = switch (url.path) {
      '/v5/direction/walking' => _fixture('walking'),
      '/v5/direction/bicycling' => _fixture('bicycling'),
      '/v5/direction/driving' => _fixture('driving'),
      '/v5/direction/transit/integrated' => _fixture('transit'),
      '/v3/weather/weatherInfo' => _fixture(url.queryParameters['extensions'] == 'all' ? 'weather-all' : 'weather-base'),
      '/v3/geocode/regeo' => _fixture('regeo'),
      '/v3/assistant/inputtips' => {
          'status': '1',
          'info': 'OK',
          'infocode': '10000',
          'tips': [
            {'id': 'B000A83M61', 'name': '北京南站', 'location': '116.378517,39.865246', 'address': '永外大街车站路12号'},
          ],
        },
      _ => fail('没想到会请求 ${url.path}'),
    };
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: ['application/json;charset=UTF-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}

class _Source implements LocationSource {
  const _Source(this.fix);

  final Fix fix;

  @override
  Future<Fix> locate({required bool ask}) async => fix;
}

void main() {
  final table = CampusPlaces.parse(File('assets/agent/campus_places.json').readAsStringSync());

  group('读高德的返回', () {
    test('步行：时长在 cost 里，轨迹接起来', () {
      final (path, _) = parsePath(_fixture('walking'), TravelMode.walk);
      expect(path!.meters, 953);
      expect(path.seconds, 762);
      expect(path.steps.first, '向东步行98米右转');
      expect(path.points.first, const LngLat(116.307956, 39.972014));
    });

    test('骑行：时长在 path 上，step_distance 是数字', () {
      final (path, _) = parsePath(_fixture('bicycling'), TravelMode.bike);
      expect(path!.seconds, 383);
      expect(path.steps, hasLength(3));
    });

    test('驾车：没有轨迹，带打车费', () {
      final (path, taxi) = parsePath(_fixture('driving'), TravelMode.drive);
      expect(path!.meters, 20926);
      expect(path.points, isEmpty);
      expect(taxi, '54');
    });

    test('公交：票价、出入口、首末班、开往哪', () {
      final route = parseTransit(_fixture('transit'));
      expect(route.taxiFee, '61');
      final plan = route.plans.first;
      expect(plan.fee, '5');
      expect(plan.walkMeters, 460);
      final ride = plan.rides.single;
      expect(ride.line, '地铁4号线大兴线');
      expect(ride.toward, '天宫院');
      expect(ride.subway, isTrue);
      expect(ride.stops, 13);
      expect(ride.entrance, 'A1西北口');
      expect(ride.exit, 'A北出口');
      expect(ride.firstAt, '05:13');
      expect(plan.lastDeparture, '23:15');
      expect(plan.legs.first, isA<WalkLeg>());
      expect(route.plans[1].rides.single.subway, isFalse);
    });

    test('天气：实况与四天预报', () {
      final w = parseWeather(_fixture('weather-base'), _fixture('weather-all'));
      expect(w.area, '海淀区');
      expect(w.now!.temperature, '-5');
      expect(w.now!.humidity, '70');
      expect(w.days, hasLength(4));
      expect(w.days[1].high, '0');
      expect(w.days[1].low, '-7');
    });

    test('路线图的点隔着取，首尾保留', () {
      final points = [for (var i = 0; i < 200; i++) LngLat(116 + i / 1000, 39.9)];
      final thinned = thin(points);
      expect(thinned, hasLength(60));
      expect(thinned.first, points.first);
      expect(thinned.last, points.last);
    });
  });

  group('route_plan', () {
    Future<(ToolOutput, Map<String, Object?>, _Amap)> run(Map<String, Object?> args, {Fix? fix, String? key = 'k'}) async {
      final amap = _Amap();
      final context = ToolContext(
        data: FakeData(),
        refs: RefTable(),
        now: DateTime(2026, 12, 11, 13, 40),
        places: PlaceSource(table: () async => table, amapKey: () async => key),
        locator: fix == null
            ? null
            : Locator(source: _Source(fix), places: () async => table, rankOnCampus: () async => true),
        amapClient: (k) => AmapClient(k, dio: Dio()..httpClientAdapter = amap),
      );
      final out = await const RoutePlanTool().run(ToolArgs(args), context);
      return (out, out.data! as Map<String, Object?>, amap);
    }

    test('从我的位置步行去校内的楼：一起给出骑行用时，起点不写名字', () async {
      final (out, data, amap) = await run({'to': '公二'}, fix: Located(table.byId('mingde_main')!.location, 10));
      expect(data['from'], '用户此刻的位置');
      expect(data['distance'], '950 米');
      expect(data['duration'], '13 分钟');
      expect(data['bike_duration'], '7 分钟');
      expect(data['view'], '<group refs="rt_1"/>');
      expect(out.location, LocationUse.from);
      final item = out.items['rt_1']! as RouteItem;
      expect(item.fromName, isNull);
      expect(item.paths.map((p) => p.mode), [TravelMode.walk, TravelMode.bike]);
      expect(amap.requested.map((u) => u.path), ['/v5/direction/walking', '/v5/direction/bicycling']);
    });

    test('公交：从学校东门出发，方案里写票价、进出站口和末班', () async {
      final (_, data, amap) = await run({'to': '北京南站', 'from': '人民大学', 'mode': 'transit', 'at': '2026-12-12 15:00'});
      final plan = (data['plans']! as List).first as Map<String, Object?>;
      expect(plan['fee'], '5 元');
      expect(plan['last_departure'], '23:15');
      expect((plan['rides']! as List).single, contains('A1西北口进站'));
      final transit = amap.requested.firstWhere((u) => u.path.contains('transit'));
      expect(transit.queryParameters['origin'], table.byId('gate_e')!.location.text);
      expect(transit.queryParameters['date'], '2026-12-12');
      expect(transit.queryParameters['time'], '15:00');
    });

    test('没有位置权限、课表也推不出：给「前往设置」的卡，不调高德', () async {
      final (out, data, amap) = await run({'to': '公二'}, fix: const NoPermission());
      expect(data['note'], contains('没有位置权限'));
      expect(out.cards.single, isA<LocationOffCard>());
      expect(amap.requested, isEmpty);
    });

    test('没填高德 Key：说明去哪填', () async {
      final (_, data, _) = await run({'to': '公二'}, key: null);
      expect(data['note'], contains('设置 › Remi › 高德地图'));
    });
  });

  group('weather', () {
    Future<(ToolOutput, Map<String, Object?>, _Amap)> run(Map<String, Object?> args, {Fix? fix}) async {
      final amap = _Amap();
      final context = ToolContext(
        data: FakeData(),
        refs: RefTable(),
        now: DateTime(2026, 12, 11, 18),
        places: PlaceSource(table: () async => table, amapKey: () async => 'k'),
        locator: fix == null
            ? null
            : Locator(source: _Source(fix), places: () async => table, rankOnCampus: () async => true),
        amapClient: (k) => AmapClient(k, dio: Dio()..httpClientAdapter = amap),
      );
      final out = await const WeatherTool().run(ToolArgs(args), context);
      return (out, out.data! as Map<String, Object?>, amap);
    }

    test('不说哪里：查学校所在的海淀区，不取位置', () async {
      final (out, data, amap) = await run({});
      expect(data['area'], '海淀区');
      expect((data['now']! as Map)['temperature'], '-5°');
      final days = data['days']! as List;
      expect((days[1] as Map)['day'], '明天');
      expect((days[1] as Map)['temperature'], '-7° 至 0°');
      expect(amap.requested.every((u) => u.queryParameters['city'] == '110108'), isTrue);
      expect(out.location, isNull);
    });

    test('「我这儿」在校外：按坐标查区县，大致位置也行', () async {
      final (out, _, amap) = await run({'where': '我'}, fix: const Located(LngLat(116.40, 39.90), 1500));
      expect(amap.requested.first.path, '/v3/geocode/regeo');
      expect(out.location, LocationUse.from);
    });
  });

  test('路线图取景按高德实测的级别', () {
    int zoom(List<LngLat> points) => int.parse(amapRouteMap('k', points, width: 335, height: 160).queryParameters['zoom']!);
    // 品园到立德楼一带，东西约 870 米。
    expect(zoom(const [LngLat(116.309453, 39.968455), LngLat(116.319679, 39.96954)]), 14);
    // 东门到北京西站，南北约 8 公里。
    expect(zoom(const [LngLat(116.319519, 39.969723), LngLat(116.326175, 39.894706)]), 9);
  });
}
