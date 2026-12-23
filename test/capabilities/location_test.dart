/// location.*：在哪栋楼、离某处多远、坐标；系统没允许、没定到位、只给大致位置时各报什么。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/places/campus_places.dart';
import 'package:rucgo/agent/places/location.dart';
import 'package:rucgo/capabilities/campus/location.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/registry.dart';

class _Source implements LocationSource {
  _Source(this.fix);

  final Fix fix;

  @override
  Future<Fix> locate({required bool ask}) async {
    expect(ask, isTrue, reason: '应用的权限允许了，系统的还没问过就问');
    return fix;
  }
}

class _Caller implements CapabilityCaller {
  @override
  String get id => 'app:demo';
  @override
  String get name => '演示';
  @override
  Set<String> get scopes => const {'location:read'};
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  final table = CampusPlaces.parse(File('assets/agent/campus_places.json').readAsStringSync());
  CampusPlace named(String name) => table.places.firstWhere((p) => p.name == name);

  Future<Object?> call(Fix fix, String name, [Map<String, Object?> args = const {}]) =>
      CapabilityRegistry(locationCapabilities(() => _Source(fix), () async => table)).call('$name@1', args, _Caller());
  Matcher fails(String code) => throwsA(isA<CapabilityError>().having((e) => e.code, 'code', code));

  final lide = named('立德楼').location;

  test('在哪栋楼：最近的一处在前，距离取整到 50 米', () async {
    final here = await call(Located(LngLat(lide.lng + 0.0001, lide.lat), 15), 'location.here') as Map;
    expect(here['onCampus'], isTrue);
    expect((here['place'] as Map)['name'], '立德楼');
    expect(here['nearby'], hasLength(5));
    for (final p in here['nearby'] as List) {
      expect((p as Map)['meters'] % 50, 0);
      expect(p, isNot(contains('lng')));
    }
  });

  test('不在学校、只有大致位置：不说是哪栋楼', () async {
    final away = await call(const Located(LngLat(116.45, 39.92), 15), 'location.here') as Map;
    expect((away['onCampus'], away['place']), (false, null));
    expect(away['nearby'], isEmpty);
    final rough = await call(Located(lide, 2000), 'location.here') as Map;
    expect((rough['onCampus'], rough['place'], rough['precise']), (true, null, false));
    await expectLater(
      call(Located(lide, 2000), 'location.distance', {'to': '立德楼'}),
      fails(CapabilityError.notAvailable),
    );
  });

  test('离某处多远：认别名和教室，找不到为空', () async {
    final way = await call(Located(lide, 15), 'location.distance', {'to': '公共教学二楼2203'}) as Map;
    expect((way['place'] as Map)['name'], contains('教学二楼'));
    expect(way['minutes'], greaterThan(0));
    expect(await call(Located(lide, 15), 'location.distance', {'to': '不存在的地方xyz'}), isNull);
  });

  test('坐标；系统没允许、没定到位', () async {
    expect(await call(Located(lide, 15.4), 'location.coordinates'), {'lng': lide.lng, 'lat': lide.lat, 'accuracy': 15});
    await expectLater(call(const NoPermission(), 'location.here'), fails(CapabilityError.declined));
    await expectLater(call(const NoFix(), 'location.here'), fails(CapabilityError.notAvailable));
  });
}
