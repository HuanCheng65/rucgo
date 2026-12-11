/// 校内地点表：教学楼、宿舍、食堂、校门这些叫得出名字的地方，坐标是高德的（GCJ-02）。
///
/// 高德的关键字搜索搜不到教学楼和校门，输入提示才搜得到，而且同学的叫法（「公二」
/// 「学活」「西2门」）它不认。表里的名字、别名、备注是对照高德和同学的说法整理的
/// （2026-12-11，Echo 核对过）。打印店、便利店这些商家不进表：开关、搬家常有，到
/// 时候实时去高德搜。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'saved_places.dart';

/// 一个经纬度（GCJ-02）。
class LngLat {
  const LngLat(this.lng, this.lat);

  /// 高德接口的写法「116.3,39.9」。读不出时为空。
  static LngLat? parse(Object? text) {
    if (text is! String) return null;
    final parts = text.split(',');
    if (parts.length != 2) return null;
    final lng = double.tryParse(parts[0].trim());
    final lat = double.tryParse(parts[1].trim());
    return lng == null || lat == null ? null : LngLat(lng, lat);
  }

  final double lng;
  final double lat;

  /// 高德接口要的写法，最多六位小数。
  String get text => '${_trim(lng)},${_trim(lat)}';

  static String _trim(double v) => v.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');

  /// 到 [other] 的直线距离，米。
  double distanceTo(LngLat other) {
    const r = 6371000.0;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(other.lat - lat);
    final dLng = rad(other.lng - lng);
    final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat)) * math.cos(rad(other.lat)) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(a));
  }

  @override
  bool operator ==(Object other) => other is LngLat && other.lng == lng && other.lat == lat;

  @override
  int get hashCode => Object.hash(lng, lat);

  @override
  String toString() => text;

  Map<String, Object?> toJson() => {'lng': lng, 'lat': lat};

  factory LngLat.fromJson(Map<String, dynamic> j) => LngLat((j['lng'] as num).toDouble(), (j['lat'] as num).toDouble());

  /// 一串点：两个一组的数，省地方。
  static List<double> listToJson(List<LngLat> points) => [for (final p in points) ...[p.lng, p.lat]];

  static List<LngLat> listFromJson(Object? json) {
    final v = (json as List? ?? const []).cast<num>();
    return [for (var i = 0; i + 1 < v.length; i += 2) LngLat(v[i].toDouble(), v[i + 1].toDouble())];
  }
}

class CampusPlace {
  const CampusPlace({
    required this.id,
    required this.name,
    required this.category,
    required this.location,
    this.aliases = const [],
    this.parent,
    this.note,
  });

  factory CampusPlace.fromJson(Map<String, dynamic> json) {
    final at = json['location'] as List<dynamic>;
    return CampusPlace(
      id: json['id'] as String,
      name: json['name'] as String,
      category: json['category'] as String,
      location: LngLat((at[0] as num).toDouble(), (at[1] as num).toDouble()),
      aliases: [for (final a in json['aliases'] as List<dynamic>? ?? const []) a as String],
      parent: json['parent'] as String?,
      note: json['note'] as String?,
    );
  }

  final String id;
  final String name;
  final String category;
  final LngLat location;
  final List<String> aliases;

  /// 所属的一片（品园 3 号楼属于品园），是另一条的 [id]。
  final String? parent;

  /// 同学要知道的一句话（「中区食堂一楼」「也叫西2门」）。
  final String? note;

  bool get isGate => category == '校门';
}

class CampusPlaces {
  CampusPlaces(this.places) : _byId = {for (final p in places) p.id: p} {
    final points = [for (final p in places) if (p.parent != 'north_campus' && p.id != 'north_campus') p.location];
    center = points.isEmpty
        ? const LngLat(116.3105, 39.9705)
        : LngLat(
            points.map((p) => p.lng).reduce((a, b) => a + b) / points.length,
            points.map((p) => p.lat).reduce((a, b) => a + b) / points.length,
          );
  }

  factory CampusPlaces.parse(String text) {
    final json = jsonDecode(text) as Map<String, dynamic>;
    return CampusPlaces([
      for (final p in json['places'] as List<dynamic>) CampusPlace.fromJson(p as Map<String, dynamic>),
    ]);
  }

  final List<CampusPlace> places;
  final Map<String, CampusPlace> _byId;

  /// 中关村校区的大致中心：表里各处（北校区除外）坐标的平均。高德搜索按它定范围。
  late final LngLat center;

  CampusPlace? byId(String id) => _byId[id];

  /// 离 [at] 最近的校门与距离。
  (CampusPlace, double)? nearestGate(LngLat at) {
    (CampusPlace, double)? best;
    for (final gate in places.where((p) => p.isGate)) {
      final d = gate.location.distanceTo(at);
      if (best == null || d < best.$2) best = (gate, d);
    }
    return best;
  }

  /// 离 [at] 最近的一处与距离。用来判断在不在校内。
  (CampusPlace, double) nearest(LngLat at) {
    var best = (places.first, places.first.location.distanceTo(at));
    for (final p in places.skip(1)) {
      final d = p.location.distanceTo(at);
      if (d < best.$2) best = (p, d);
    }
    return best;
  }

  /// 按名字找。先认全名与别名；说法里带着某处的名字（「校医院在哪」）取最长的那几个；
  /// 再退一步取名字里含着说法的（「品园」→ 品园各楼），最多 [limit] 条。
  List<CampusPlace> match(String query, {int limit = 8}) {
    final q = normalize(query);
    if (q.isEmpty) return const [];
    final exact = [for (final p in places) if (_names(p).contains(q)) p];
    if (exact.isNotEmpty) return exact;

    // 说法里含着名字：取最长的名字，「明德法学楼」不再带上「明德楼」「明德」。
    var longest = 0;
    final within = <CampusPlace>[];
    for (final p in places) {
      final hit = _names(p).where((n) => n.length >= 2 && q.contains(n)).fold(0, (m, n) => math.max(m, n.length));
      if (hit == 0) continue;
      if (hit > longest) {
        longest = hit;
        within.clear();
      }
      if (hit == longest) within.add(p);
    }
    if (within.isNotEmpty) return within.take(limit).toList();

    if (q.length < 2) return const [];
    final containing = [
      for (final p in places)
        if (_names(p).any((n) => n.contains(q))) p,
    ]..sort((a, b) => a.name.length.compareTo(b.name.length));
    return containing.take(limit).toList();
  }

  final _normalized = <String, Set<String>>{};

  Set<String> _names(CampusPlace p) => _normalized[p.id] ??= {normalize(p.name), for (final a in p.aliases) normalize(a)};

  static const _digits = {'一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9};

  /// 说法换成一种写法再比：去掉校名、校区与标点，中文数字换成阿拉伯数字，「号楼」「号」
  /// 写成「楼」。
  static String normalize(String text) {
    var s = text.toLowerCase().replaceAll(RegExp(r'[\s，。、,.!?！？「」“”"()（）·\-]'), '');
    for (final prefix in ['中国人民大学', '人民大学', '中关村校区']) {
      s = s.replaceAll(prefix, '');
    }
    if (s.startsWith('人大') && s.length > 2) s = s.substring(2);
    // 「十二」「二十二」「十」这类：只换紧跟着号、楼、门、区的。
    s = s.replaceAllMapped(RegExp(r'([一二两三四五六七八九十]+)(?=号|楼|门|区|食堂)'), (m) => '${_number(m[1]!) ?? m[1]}');
    s = s.replaceAll('号楼', '楼');
    return s.replaceAllMapped(RegExp(r'(\d)号'), (m) => '${m[1]}楼');
  }

  static int? _number(String text) {
    if (!text.contains('十')) {
      return text.length == 1 ? _digits[text] : null;
    }
    final parts = text.split('十');
    if (parts.length != 2) return null;
    final tens = parts[0].isEmpty ? 1 : _digits[parts[0]];
    final ones = parts[1].isEmpty ? 0 : _digits[parts[1]];
    return tens == null || ones == null ? null : tens * 10 + ones;
  }
}

/// 查地点要用的：校内地点表，与用户填的高德 Key（没填为空）。每次用时现取，用户在设置
/// 里改了 Key 下一问就生效。
class PlaceSource {
  const PlaceSource({required this.table, required this.amapKey, this.saved = _none, this.remember});

  final Future<CampusPlaces> Function() table;
  final Future<String?> Function() amapKey;

  /// 用户的常用地点（宿舍已按绑定的房间填好）。
  final Future<List<SavedPlace>> Function() saved;

  /// 存一项常用地点（新加或按 id 改写），返回存下的那一项。为空时不能存。
  final Future<SavedPlace> Function(SavedPlace place)? remember;

  static Future<List<SavedPlace>> _none() async => const [];
}
