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
import 'package:rucgo/agent/places/saved_places.dart';
import 'package:rucgo/agent/tools/place_save.dart';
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
    Future<(ToolOutput, Map<String, Object?>, _Amap)> run(Map<String, Object?> args,
        {Fix? fix, String? key = 'k', List<SavedPlace> saved = const []}) async {
      final amap = _Amap();
      final context = ToolContext(
        data: FakeData(),
        refs: RefTable(),
        now: DateTime(2026, 12, 11, 13, 40),
        places: PlaceSource(table: () async => table, amapKey: () async => key, saved: () async => saved),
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

    test('常用地点：「从宿舍」按绑定的楼出发，卡片上写用户起的名字', () async {
      final dorm = dormPlace(null, building: '知行3号楼', room: '532', table: table);
      final (out, _, amap) = await run({'to': '公二', 'from': '我的宿舍'}, saved: [dorm]);
      final item = out.items['rt_1']! as RouteItem;
      expect(item.fromName, '宿舍');
      expect(amap.requested.first.queryParameters['origin'], dorm.spot!.location.text);
    });

    test('没填高德 Key：说明去哪填', () async {
      final (_, data, _) = await run({'to': '公二'}, key: null);
      expect(data['note'], contains('设置 › Remi › 外部工具 › 高德地图'));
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

  group('常用地点', () {
    test('认名字：「我的实验室」「实验室那儿」；没地点的不认', () {
      const lab = SavedPlace(id: 'sp1', label: '实验室', icon: PlaceIcon.lab, hue: 5,
          spot: SavedSpot(name: '立德楼', location: LngLat(116.3198, 39.969)), note: '7 层');
      const empty = SavedPlace(id: 'dorm', label: '宿舍', icon: PlaceIcon.home, hue: 0);
      expect(findSaved([lab, empty], '我的实验室'), same(lab));
      expect(findSaved([lab, empty], '实验室那儿'), same(lab));
      expect(findSaved([lab, empty], '宿舍'), isNull);
      expect(findSaved([lab], '实验'), isNull);
      expect(savedPlacesLine([lab, empty]), '实验室：立德楼（7 层）');
    });

    test('存取：宿舍只存外观，地点与房间号用时填上', () {
      final dorm = dormPlace(SavedPlace.dormDefault.copyWith(hue: 4), building: '知行3号楼', room: '532', table: table);
      expect(dorm.hue, 4);
      expect(dorm.note, '532');
      expect(dorm.spot!.campusId, isNotNull);
      final back = decodeSavedPlaces(encodeSavedPlaces([dorm]));
      expect(back.single.spot, isNull);
      expect(back.single.note, isNull);
      expect(back.single.hue, 4);
      expect(decodeSavedPlaces('不是 JSON'), isEmpty);
    });

    test('place_save：校内的记地点表编号，按名字给默认外观；同名改写', () async {
      var saved = <SavedPlace>[];
      final context = ToolContext(
        data: FakeData(),
        refs: RefTable(),
        now: DateTime(2026, 12, 11, 21),
        places: PlaceSource(
          table: () async => table,
          amapKey: () async => null,
          saved: () async => saved,
          remember: (p) async {
            final stored = p.id.isEmpty ? p.copyWithId('sp${saved.length + 1}') : p;
            saved = [for (final o in saved) if (o.id != stored.id) o, stored];
            return stored;
          },
        ),
      );
      var out = await const PlaceSaveTool().run(ToolArgs(const {'label': '实验室', 'place': '立德楼', 'note': '7 层'}), context);
      expect((out.data! as Map)['saved'], '实验室');
      expect(saved.single.spot!.campusId, 'lide');
      expect(saved.single.icon, PlaceIcon.lab);
      out = await const PlaceSaveTool().run(ToolArgs(const {'label': '实验室', 'place': '公二'}), context);
      expect(saved.single.id, 'sp1');
      expect((out.data! as Map)['replaced'], contains('立德楼'));
      expect(
        () => const PlaceSaveTool().run(ToolArgs(const {'label': '住处', 'place': '世纪城'}), context),
        throwsA(isA<ToolArgumentError>().having((e) => e.message, 'message', contains('高德 Key'))),
      );
    });
  });
}
