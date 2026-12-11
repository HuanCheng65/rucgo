/// 用户在哪：工具里的「我」。
///
/// 位置只交给工具用：路线的起点、周边搜索的中心、结果按远近排。模型拿到的只有工具算
/// 好的「120 米」「步行 6 分钟」，看不到坐标；坐标除了发给高德，不写进对话记录和记忆。
///
/// 什么时候用（2026-12-11 Echo 定）：
/// - 用户说「我」「从这儿」「附近」：取位置。第一次时弹系统权限框，拒绝过一次就不再弹，
///   回答里请用户到系统设置里开。
/// - 在校内且有权限：空教室、研讨间、食堂人数、校内地点这些结果按远近排。在校外不排。
/// - 只给了大致位置（误差上千米）：不排远近、不算步行时间，只用来判断在不在校内。
/// - 没有权限：按今天上一节课的教室推测，距离前写「约」。
library;

import 'dart:math' as math;

import 'campus_places.dart';

/// 手机给的 GPS 坐标（WGS-84）换成高德用的 GCJ-02。国外的坐标不偏移，原样返回。
///
/// 公开的换算公式，与高德坐标转换接口的结果相差 1 米以内（测试里对过接口的真返回），
/// 不用为它花接口额度。
LngLat wgsToGcj(LngLat p) {
  if (_outsideChina(p)) return p;
  const a = 6378245.0;
  const ee = 0.00669342162296594323;
  var dLat = _lat(p.lng - 105.0, p.lat - 35.0);
  var dLng = _lng(p.lng - 105.0, p.lat - 35.0);
  final radLat = p.lat / 180.0 * math.pi;
  var magic = math.sin(radLat);
  magic = 1 - ee * magic * magic;
  final sqrtMagic = math.sqrt(magic);
  dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * math.pi);
  dLng = (dLng * 180.0) / (a / sqrtMagic * math.cos(radLat) * math.pi);
  return LngLat(p.lng + dLng, p.lat + dLat);
}

bool _outsideChina(LngLat p) => p.lng < 72.004 || p.lng > 137.8347 || p.lat < 0.8293 || p.lat > 55.8271;

double _lat(double x, double y) {
  var r = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * math.sqrt(x.abs());
  r += (20.0 * math.sin(6.0 * x * math.pi) + 20.0 * math.sin(2.0 * x * math.pi)) * 2.0 / 3.0;
  r += (20.0 * math.sin(y * math.pi) + 40.0 * math.sin(y / 3.0 * math.pi)) * 2.0 / 3.0;
  r += (160.0 * math.sin(y / 12.0 * math.pi) + 320 * math.sin(y * math.pi / 30.0)) * 2.0 / 3.0;
  return r;
}

double _lng(double x, double y) {
  var r = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * math.sqrt(x.abs());
  r += (20.0 * math.sin(6.0 * x * math.pi) + 20.0 * math.sin(2.0 * x * math.pi)) * 2.0 / 3.0;
  r += (20.0 * math.sin(x * math.pi) + 40.0 * math.sin(x / 3.0 * math.pi)) * 2.0 / 3.0;
  r += (150.0 * math.sin(x / 12.0 * math.pi) + 300.0 * math.sin(x / 30.0 * math.pi)) * 2.0 / 3.0;
  return r;
}

/// 取一次位置的结果。
sealed class Fix {
  const Fix();
}

/// 取到了。[at] 已换成 GCJ-02，[accuracy] 是误差半径（米）。
class Located extends Fix {
  const Located(this.at, this.accuracy);

  final LngLat at;
  final double accuracy;

  /// 误差在这以内才排远近、算步行时间。安卓「大致位置」的误差在一两千米。
  static const preciseWithin = 300.0;

  bool get precise => accuracy <= preciseWithin;
}

/// 没有权限：用户拒绝过，或从没问过而这次不该问。
class NoPermission extends Fix {
  const NoPermission();
}

/// 有权限但没取到：定位关着、超时。
class NoFix extends Fix {
  const NoFix();
}

/// 平台那一头：权限与取位置。测试里换成假的。
abstract interface class LocationSource {
  /// 取一次位置。从没问过权限时，[ask] 为真就弹系统框；问过一次（不论结果）就不再弹。
  Future<Fix> locate({required bool ask});
}

/// 「我」在哪。
class Origin {
  const Origin(this.at, {this.guessedFrom});

  final LngLat at;

  /// 没有位置权限、按课表推测时，推测所依据的那栋楼；用户自己的位置为空。
  final String? guessedFrom;

  bool get guessed => guessedFrom != null;
}

/// 用户说「我」时的结果。
sealed class Me {
  const Me();
}

class MeAt extends Me {
  const MeAt(this.origin);

  final Origin origin;
}

/// 拒绝过位置权限，课表也推不出来。
class MeDenied extends Me {
  const MeDenied();
}

/// 只有大致位置。[onCampus] 是能不能判断出在校内。
class MeCoarse extends Me {
  const MeCoarse({required this.onCampus});

  final bool onCampus;
}

/// 有权限但没取到。
class MeUnavailable extends Me {
  const MeUnavailable();
}

/// 工具用的定位：把权限、精度、校内校外、课表推测这些规则收在一处。
class Locator {
  Locator({
    required this.source,
    required this.places,
    required this.rankOnCampus,
    this.lastClassroom,
  });

  final LocationSource source;
  final Future<CampusPlaces> Function() places;

  /// 设置 › 位置 ›「校内结果按距离排序」。
  final Future<bool> Function() rankOnCampus;

  /// 今天正在上或刚下的那节课的教室（如「公共教学二楼2203」），没有为空。
  final Future<String?> Function()? lastClassroom;

  /// 离哪个校内地点这么近以内算在校内（米）。
  static const campusWithin = 400.0;

  Fix? _fix;
  Future<Fix>? _pending;

  /// 一问里只取一次：几个工具同时要也只弹一次框、只定一次位。
  Future<Fix> _locate() {
    if (_fix case final Fix fix) return Future.value(fix);
    return _pending ??= source.locate(ask: true).then((fix) => _fix = fix).whenComplete(() => _pending = null);
  }

  Future<bool> onCampus(LngLat at) async => (await places()).nearest(at).$2 <= campusWithin;

  /// 用户在哪，大致位置也算（查天气只要知道在哪个区县）。没有权限、没取到为空。
  Future<LngLat?> here() async => switch (await _locate()) {
        Located(:final at) => at,
        _ => null,
      };

  /// 用户明说「我」「从这儿」「附近」时。
  Future<Me> me() async {
    switch (await _locate()) {
      case Located(:final at, precise: true):
        return MeAt(Origin(at));
      case Located(:final at):
        return MeCoarse(onCampus: await onCampus(at));
      case NoFix():
        return const MeUnavailable();
      case NoPermission():
        final guess = await _guess();
        return guess == null ? const MeDenied() : MeAt(guess);
    }
  }

  /// 结果自动按远近排时：在校内、位置精确才排；没有权限时按课表推测。为空就不排。
  Future<Origin?> forRanking() async {
    if (!await rankOnCampus()) return null;
    switch (await _locate()) {
      case Located(:final at, precise: true) when await onCampus(at):
        return Origin(at);
      case Located() || NoFix():
        return null;
      case NoPermission():
        return _guess();
    }
  }

  Future<Origin?> _guess() async {
    final room = await lastClassroom?.call();
    if (room == null || room.isEmpty) return null;
    final place = (await places()).match(room).firstOrNull;
    return place == null ? null : Origin(place.location, guessedFrom: place.name);
  }
}

/// 步行时间：直线距离按路网绕行 1.3 倍、每分钟 75 米估，至少 1 分钟。只用于排远近时
/// 顺带给的估计；真要走的路线用 route_plan。
int walkMinutes(double meters) => math.max(1, (meters * 1.3 / 75).round());

/// 「120 米」「1.2 公里」。推测的位置前面加「约」。
String distanceText(double meters, {bool rough = false}) {
  final text = meters < 1000 ? '${math.max(10, (meters / 10).round() * 10)} 米' : '${(meters / 100).round() / 10} 公里';
  return rough ? '约 $text' : text;
}
