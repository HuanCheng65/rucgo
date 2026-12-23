/// location.*：用户此刻在哪栋楼、离某处多远、步行几分钟；确实要自己算的才给坐标。
///
/// 复用 Remi 用的定位与校内地点表（agent/places）。只在用户正看着应用时取，没有后台定位。
library;

import '../../agent/places/campus_places.dart';
import '../../agent/places/location.dart';
import '../capability.dart';

List<Capability> locationCapabilities(LocationSource Function() source, Future<CampusPlaces> Function() table) {
  /// 应用的权限已经由用户允许；手机系统还没问过的，这时问。
  Future<Located> locate() async => switch (await source().locate(ask: true)) {
    final Located fix => fix,
    NoPermission() => throw const CapabilityError(
      CapabilityError.declined,
      '手机系统未允许 RUCGo 使用位置，可在系统设置中开启',
    ),
    NoFix() => throw const CapabilityError(CapabilityError.notAvailable, '未取得当前位置，请确认手机的定位服务已开启'),
  };

  Capability read(String name, String description, Future<Object?> Function(Map<String, Object?> a) run) => Capability(
    name: name,
    version: 1,
    consequence: Consequence.read,
    scope: 'location:read',
    description: description,
    run: (caller, a) => run(a),
  );

  return [
    read(
      'location.here',
      '用户此刻在哪栋楼附近：{onCampus, place: {id, name, category, meters} | null, nearby: [同样的，由近到远，最多 5 处], precise}。'
          '不在中关村校区、或系统只给大致位置（precise 为 false）时 place 为 null、nearby 为空。',
      (a) async {
        final fix = await locate();
        final near = _buildings(await table(), fix.at);
        final on = near.isNotEmpty && near.first.$2 <= Locator.campusWithin + (fix.precise ? 0 : fix.accuracy);
        final shown = [
          if (on && fix.precise)
            for (final (p, meters) in near.take(5)) {..._place(p), 'meters': _round(meters)},
        ];
        return {'onCampus': on, 'place': shown.firstOrNull, 'nearby': shown, 'precise': fix.precise};
      },
    ),
    read(
      'location.distance',
      '用户离校内一处（to，名字、别名或教室，如「公共教学二楼2203」）多远：{place: {id, name, category}, meters, minutes}，'
          'minutes 是步行估计。找不到这处为 null；系统只给大致位置时报 not_available。',
      (a) async {
        final to = a.need<String>('to').trim();
        final place = to.isEmpty ? null : (await table()).match(to, limit: 1).firstOrNull;
        if (place == null) return null;
        final fix = await locate();
        if (!fix.precise) {
          throw const CapabilityError(CapabilityError.notAvailable, '手机系统只允许 RUCGo 使用大致位置，无法计算距离');
        }
        final meters = fix.at.distanceTo(place.location);
        return {'place': _place(place), 'meters': _round(meters), 'minutes': walkMinutes(meters)};
      },
    ),
    read(
      'location.coordinates',
      '用户此刻的坐标：{lng, lat, accuracy}，GCJ-02，accuracy 是误差半径（米）。知道在哪栋楼、离某处多远就够的用另外两个。',
      (a) async {
        final fix = await locate();
        return {'lng': fix.at.lng, 'lat': fix.at.lat, 'accuracy': fix.accuracy.round()};
      },
    ),
  ];
}

Map<String, Object?> _place(CampusPlace p) => {'id': p.id, 'name': p.name, 'category': p.category};

/// 楼、食堂这些叫得出名字的一处，由近到远；校门和一整片（品园）不算。
List<(CampusPlace, double)> _buildings(CampusPlaces table, LngLat at) {
  final areas = {for (final p in table.places) ?p.parent};
  return [
    for (final p in table.places)
      if (!p.isGate && !areas.contains(p.id)) (p, p.location.distanceTo(at)),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
}

/// 取整到 50 米：没有要坐标的应用，不能拿到几处的距离反推出坐标。
int _round(double meters) => (meters / 50).round() * 50;
