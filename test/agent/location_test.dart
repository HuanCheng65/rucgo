import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/campus_places.dart';
import 'package:rucgo/agent/places/location.dart';
import 'package:rucgo/agent/places/nearby.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';

import 'fake_data.dart';

class _Source implements LocationSource {
  _Source(this.fix);

  final Fix fix;
  var calls = 0;

  @override
  Future<Fix> locate({required bool ask}) async {
    calls++;
    return fix;
  }
}

void main() {
  final table = CampusPlaces.parse(File('assets/agent/campus_places.json').readAsStringSync());
  LngLat at(String id) => table.byId(id)!.location;

  Locator locator(Fix fix, {bool rank = true, String? lastClass, _Source? source}) => Locator(
        source: source ?? _Source(fix),
        places: () async => table,
        rankOnCampus: () async => rank,
        lastClassroom: () async => lastClass,
      );

  group('「我」', () {
    test('位置精确：就是用户的位置', () async {
      final me = await locator(Located(at('gj2'), 15)).me();
      expect(me, isA<MeAt>());
      expect((me as MeAt).origin.guessed, isFalse);
    });

    test('只有大致位置：不当作具体的点，只说在不在校内', () async {
      expect(await locator(Located(at('gj2'), 1500)).me(), isA<MeCoarse>().having((m) => m.onCampus, 'onCampus', true));
      expect(await locator(const Located(LngLat(116.40, 39.90), 1500)).me(),
          isA<MeCoarse>().having((m) => m.onCampus, 'onCampus', false));
    });

    test('没有权限：按今天上一节课的教室推测，推不出就说没有权限', () async {
      final me = await locator(const NoPermission(), lastClass: '公共教学二楼2203').me();
      expect((me as MeAt).origin.guessedFrom, '公共教学二楼');
      expect(await locator(const NoPermission()).me(), isA<MeDenied>());
    });

    test('一问里只取一次位置', () async {
      final source = _Source(Located(at('gj2'), 15));
      final l = locator(source.fix, source: source);
      await Future.wait([l.me(), l.forRanking(), l.forRanking()]);
      expect(source.calls, 1);
    });
  });

  group('按距离排', () {
    test('在校内、位置精确才排', () async {
      expect(await locator(Located(at('gj2'), 15)).forRanking(), isNotNull);
      expect(await locator(Located(at('gj2'), 1500)).forRanking(), isNull, reason: '大致位置不排');
      expect(await locator(const Located(LngLat(116.40, 39.90), 10)).forRanking(), isNull, reason: '在校外不排');
      expect(await locator(Located(at('gj2'), 15), rank: false).forRanking(), isNull, reason: '设置里关了');
      expect(await locator(const NoFix()).forRanking(), isNull);
    });

    test('近的在前，认不出的放后面、保持原来的先后', () async {
      final near = Nearby(Origin(at('gj2')), table);
      final sorted = near.sort(['明德主楼', '不认识的楼', '公共教学一楼', '公共教学二楼'], (n) => near.metersTo([n]));
      expect(sorted, ['公共教学二楼', '公共教学一楼', '明德主楼', '不认识的楼']);
      expect(near.fields(near.metersTo(['公共教学一楼'])), {'distance': '120 米', 'walk': '约 2 分钟'});
      expect(near.use, LocationUse.here);
    });

    test('推测的位置：距离前写「约」，说明里交代是推测的', () {
      final near = Nearby(Origin(at('gj1'), guessedFrom: '公共教学一楼'), table);
      expect(near.fields(near.metersTo(['公共教学二楼']))['distance'], startsWith('约 '));
      expect(near.basis, contains('推测'));
      expect(near.use, LocationUse.guessed);
    });

    test('后台的自动任务没有定位：不排', () async {
      final context = ToolContext(data: FakeData(), refs: RefTable(), now: DateTime(2026, 12, 11, 10));
      expect(await Nearby.of(context), isNull);
    });
  });

  test('GPS 坐标换成高德坐标：与高德坐标转换接口的真返回相差 1 米以内', () {
    // 2026-12-11 在 Echo 电脑上调 v3/assistant/coordinate/convert?coordsys=gps 的结果。
    const pairs = [
      (LngLat(116.3, 39.97), LngLat(116.306081271702, 39.971262749566)),
      (LngLat(116.31, 39.96), LngLat(116.31609998915, 39.961279296875)),
      (LngLat(121.47, 31.23), LngLat(121.474535047744, 31.22806749132)),
    ];
    for (final (gps, amap) in pairs) {
      expect(wgsToGcj(gps).distanceTo(amap), lessThan(1));
    }
    expect(wgsToGcj(const LngLat(-0.12, 51.5)), const LngLat(-0.12, 51.5), reason: '国外不偏移');
  });

  test('距离的写法', () {
    expect(distanceText(4), '10 米');
    expect(distanceText(124), '120 米');
    expect(distanceText(1260), '1.3 公里');
    expect(distanceText(124, rough: true), '约 120 米');
    expect(walkMinutes(450), 8);
    expect(isMe('我'), isTrue);
    expect(isMe('附近'), isTrue);
    expect(isMe('品园'), isFalse);
  });
}
