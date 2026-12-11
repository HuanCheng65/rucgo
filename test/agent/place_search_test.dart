import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/amap.dart';
import 'package:rucgo/agent/places/campus_places.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/place_search.dart';
import 'package:rucgo/agent/views.dart';

import 'fake_data.dart';

/// 假的高德：按路径回包，记下请求过的地址。
class _Amap implements HttpClientAdapter {
  _Amap(this.reply);

  final Map<String, Object?> Function(Uri url) reply;
  final requested = <Uri>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requested.add(options.uri);
    return ResponseBody.fromString(jsonEncode(reply(options.uri)), 200, headers: {
      Headers.contentTypeHeader: ['application/json;charset=UTF-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}

// 照高德的回包形状写（2026-12-11 在 Echo 电脑上取的真回包）：没值的字段是 []。
Map<String, Object?> _tips(List<Map<String, Object?>> tips) =>
    {'status': '1', 'info': 'OK', 'infocode': '10000', 'count': '${tips.length}', 'tips': tips};

Map<String, Object?> _pois(List<Map<String, Object?>> pois) =>
    {'status': '1', 'info': 'OK', 'infocode': '10000', 'count': '${pois.length}', 'pois': pois};

final _printShop = {
  'parent': '',
  'address': '中关村大街甲59号文化大厦B1层',
  'business': {'tel': '010-62510000;13800000000', 'opentime_today': '08:30-22:00', 'business_area': '中关村'},
  'distance': '236',
  'pname': '北京市',
  'cityname': '北京市',
  'type': '生活服务;生活服务场所;复印打印店',
  'typecode': '071900',
  'adname': '海淀区',
  'name': '图文快印(人大店)',
  'location': '116.312114,39.969721',
  'id': 'B0FFTEST01',
};

void main() {
  final table = CampusPlaces.parse(File('assets/agent/campus_places.json').readAsStringSync());

  group('校内地点表', () {
    test('叫法换成一种写法再比', () {
      expect(CampusPlaces.normalize('公共教学二楼'), '公共教学2楼');
      expect(CampusPlaces.normalize('公共教学2号楼'), '公共教学2楼');
      expect(CampusPlaces.normalize('静园十二号楼'), '静园12楼');
      expect(CampusPlaces.normalize('西二门'), '西2门');
      expect(CampusPlaces.normalize('中国人民大学 校医院'), '校医院');
    });

    test('全名、别名、同学的叫法都认', () {
      List<String> ids(String q) => [for (final p in table.match(q)) p.id];
      expect(ids('公二'), ['gj2']);
      expect(ids('公共教学四楼'), ['gj4']);
      expect(ids('静园三号楼'), ['jingyuan_3']);
      expect(ids('西2门'), ['gate_sw']);
      expect(ids('小北门'), ['gate_small_n']);
      expect(ids('体育馆'), ['century']);
      expect(ids('学活'), ['sac']);
      expect(ids('校园卡服务中心'), ['service_hall']);
      // 说法里带着名字：取最长的那个。
      expect(ids('校医院在哪里'), ['hospital']);
      expect(ids('明德法学楼怎么走'), ['mingde_law']);
      // 一片的名字认那一片本身，不把各楼都拉出来。
      expect(ids('品园'), ['pinyuan']);
      expect(ids('打印店'), isEmpty);
    });

    test('最近的校门', () {
      final (gate, meters) = table.nearestGate(table.byId('gj4')!.location)!;
      expect(gate.id, 'gate_ne');
      expect(meters, lessThan(500));
    });
  });

  group('place_search', () {
    Future<(ToolOutput, Map<String, Object?>)> run(
      Map<String, Object?> args, {
      String? key,
      _Amap? amap,
      RefTable? refs,
    }) async {
      final context = ToolContext(
        data: FakeData(),
        refs: refs ?? RefTable(),
        now: DateTime(2026, 12, 11, 10),
        places: PlaceSource(table: () async => table, amapKey: () async => key),
        amapClient: (k) => AmapClient(k, dio: Dio()..httpClientAdapter = amap ?? _Amap((_) => fail('不该调高德'))),
      );
      final out = await const PlaceSearchTool().run(ToolArgs(args), context);
      return (out, out.data! as Map<String, Object?>);
    }

    test('表里有的不调高德，给地点卡、备注与最近的校门', () async {
      final (out, data) = await run({'query': '清真餐厅'}, key: 'k');
      expect(data['source'], '校内地点表');
      final place = (data['places']! as List).single as Map<String, Object?>;
      expect(place['id'], 'pl_1');
      expect(place['note'], contains('中区食堂一楼'));
      expect(place['nearest_gate'], isA<String>());
      expect(data['view'], '<group refs="pl_1"/>');
      final item = out.items['pl_1']! as PlaceItem;
      expect(item.name, '清真餐厅');
      expect(item.detail, contains('中区食堂一楼'));
      expect(out.counts, {DataKind.places: 1});
    });

    test('宿舍楼带上所属的一片', () async {
      final (_, data) = await run({'query': '品园3楼'});
      final place = (data['places']! as List).single as Map<String, Object?>;
      expect(place['name'], '品园3号楼');
      expect(place['in'], '品园');
    });

    test('表里没有又没填 Key：说清去哪填，不报错', () async {
      final (out, data) = await run({'query': '打印店', 'near': '人民大学'});
      expect(data['places'], isEmpty);
      expect(data['note'], contains('设置 › Remi › 外部工具 › 高德地图'));
      expect(out.items, isEmpty);
    });

    test('表里没有：高德输入提示，只留校区附近、有坐标的', () async {
      final amap = _Amap((url) {
        expect(url.path, '/v3/assistant/inputtips');
        expect(url.queryParameters['key'], 'k');
        expect(url.queryParameters['citylimit'], 'true');
        return _tips([
          {
            'id': 'B000A1',
            'name': '中国人民大学国学馆东侧草坪',
            'district': '北京市海淀区',
            'adcode': '110108',
            'location': '116.3095,39.9712',
            'address': '中关村大街59号',
            'typecode': '110101',
          },
          // 公交线路这类没有坐标。
          {'id': [], 'name': '人大草坪(公交站)', 'district': [], 'adcode': [], 'location': [], 'address': [], 'typecode': ''},
          // 远在别处的同名地点。
          {'id': 'B000A2', 'name': '某某草坪', 'district': '北京市朝阳区', 'location': '116.48,39.92', 'address': [], 'typecode': ''},
        ]);
      });
      final (out, data) = await run({'query': '草坪'}, key: 'k', amap: amap);
      expect(amap.requested, hasLength(1));
      expect(data['source'], contains('高德'));
      final places = data['places']! as List;
      expect(places, hasLength(1));
      expect((places.single as Map)['name'], '中国人民大学国学馆东侧草坪');
      expect((out.items['pl_1']! as PlaceItem).location, const LngLat(116.3095, 39.9712));
    });

    test('附近的店铺：以表里的地点为中心周边搜索，带电话与营业时间', () async {
      final amap = _Amap((url) {
        expect(url.path, '/v5/place/around');
        expect(url.queryParameters['keywords'], '打印店');
        expect(url.queryParameters['location'], table.byId('gj2')!.location.text);
        expect(url.queryParameters['show_fields'], 'business');
        return _pois([_printShop]);
      });
      final (out, data) = await run({'query': '打印店', 'near': '公二'}, key: 'k', amap: amap);
      final place = (data['places']! as List).single as Map<String, Object?>;
      expect(place['type'], '复印打印店');
      expect(place['tel'], '010-62510000');
      expect(place['open_today'], '08:30-22:00');
      expect(place['distance'], '公共教学二楼直线约 240 米');
      final item = out.items['pl_1']! as PlaceItem;
      expect(item.tel, '010-62510000');
      expect(item.detail, contains('离公共教学二楼约 240 米'));
    });

    test('near 可以写上一次的 pl_ 编号', () async {
      final refs = RefTable();
      await run({'query': '世纪馆'}, refs: refs);
      final amap = _Amap((url) {
        expect(url.queryParameters['location'], table.byId('century')!.location.text);
        return _pois([]);
      });
      final (_, data) = await run({'query': '便利店', 'near': 'pl_1'}, key: 'k', amap: amap, refs: refs);
      expect(data['places'], isEmpty);
      expect(data['note'], contains('没找到'));
    });

    test('Key 不对：写进 missing，说清去设置里检查', () async {
      final amap = _Amap((_) => {'status': '0', 'info': 'INVALID_USER_KEY', 'infocode': '10001'});
      final (out, data) = await run({'query': '打印店', 'near': '人民大学'}, key: 'bad', amap: amap);
      final missing = (data['missing']! as List).single as Map;
      expect(missing['reason'], contains('Key 不对'));
      expect(missing['reason'], contains('设置 › Remi › 外部工具 › 高德地图'));
      expect(out.missing, {DataKind.places});
    });

    test('near 认不出又没 Key：参数错', () async {
      expect(() => run({'query': '打印店', 'near': '火星'}), throwsA(isA<ToolArgumentError>()));
    });
  });

  test('静态地图与打开地图的地址', () {
    const at = LngLat(116.310366, 39.970624);
    final map = amapStaticMap('k', at, width: 360, height: 148);
    expect(map.queryParameters, {'location': '116.310366,39.970624', 'zoom': '17', 'size': '360*148', 'scale': '2', 'key': 'k'});
    expect(amapRoute(at, '公共教学二楼').queryParameters['to'], '116.310366,39.970624,公共教学二楼');
    final app = amapAppRoute(at, '公共教学二楼');
    expect(app.toString(), startsWith('amapuri://route/plan/?'));
    expect(app.queryParameters, containsPair('dlat', '39.970624'));
    expect(app.queryParameters, containsPair('dlon', '116.310366'));
    expect(app.queryParameters, containsPair('t', '2'));
  });
}
