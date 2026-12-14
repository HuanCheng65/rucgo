/// 设置 › 位置，与工具里「我」的平台那一头（权限、取位置）。规则见
/// `agent/places/location.dart`。
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/assistant_data.dart';
import '../agent/places/campus_places.dart';
import '../agent/places/location.dart';
import 'dependencies.dart';
import 'places.dart';

abstract final class LocationKeys {
  /// 弹过系统权限框没有。弹过一次（不论允许与否）就不再弹。
  static const asked = 'location.asked';

  /// 校内结果按距离排序，默认开。
  static const rank = 'location.rankOnCampus';

  /// 「此刻」显示步行时间，默认关。
  static const walkInNow = 'location.walkInNow';

  /// 常用地点，整张表一个 JSON（见 `saved_places.dart`）。
  static const saved = 'location.savedPlaces';

  static const all = {asked, rank, walkInNow, saved};
}

class LocationPrefs {
  const LocationPrefs({this.rank = true, this.walkInNow = false});

  final bool rank;
  final bool walkInNow;
}

class LocationSettingsNotifier extends Notifier<LocationPrefs> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  LocationPrefs build() {
    final prefs = ref.watch(preferencesProvider);
    return LocationPrefs(
      rank: prefs.getBool(LocationKeys.rank) ?? true,
      walkInNow: prefs.getBool(LocationKeys.walkInNow) ?? false,
    );
  }

  Future<void> setRank(bool on) async {
    await _prefs.setBool(LocationKeys.rank, on);
    state = LocationPrefs(rank: on, walkInNow: state.walkInNow);
  }

  Future<void> setWalkInNow(bool on) async {
    await _prefs.setBool(LocationKeys.walkInNow, on);
    state = LocationPrefs(rank: state.rank, walkInNow: on);
  }
}

final locationSettingsProvider =
    NotifierProvider<LocationSettingsNotifier, LocationPrefs>(LocationSettingsNotifier.new, name: 'locationSettings');

/// 系统权限此刻是什么样，设置页显示用。
enum LocationAccess { notAsked, denied, coarse, whileInUse }

Future<LocationAccess> locationAccess(SharedPreferencesWithCache prefs) async {
  final permission = await Geolocator.checkPermission();
  switch (permission) {
    case LocationPermission.denied:
      return prefs.getBool(LocationKeys.asked) ?? false ? LocationAccess.denied : LocationAccess.notAsked;
    case LocationPermission.deniedForever || LocationPermission.unableToDetermine:
      return LocationAccess.denied;
    case LocationPermission.whileInUse || LocationPermission.always:
      final accuracy = await Geolocator.getLocationAccuracy();
      return accuracy == LocationAccuracyStatus.reduced ? LocationAccess.coarse : LocationAccess.whileInUse;
  }
}

final locationAccessProvider = FutureProvider.autoDispose<LocationAccess>(
  (ref) => locationAccess(ref.watch(preferencesProvider)),
  name: 'locationAccess',
);

/// 手机上的定位。只在前台、用到时取；取到的位置在内存里留两分钟，连着问不重复定位。
class DeviceLocation implements LocationSource {
  DeviceLocation(this._prefs);

  final SharedPreferencesWithCache _prefs;

  static const _fresh = Duration(minutes: 2);
  static (Located, DateTime)? _last;

  @override
  Future<Fix> locate({required bool ask}) async {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      if (!ask || (_prefs.getBool(LocationKeys.asked) ?? false)) return const NoPermission();
      await _prefs.setBool(LocationKeys.asked, true);
      permission = await Geolocator.requestPermission();
    }
    if (permission != LocationPermission.whileInUse && permission != LocationPermission.always) {
      return const NoPermission();
    }
    if (_last case (final fix, final at) when DateTime.now().difference(at) < _fresh) return fix;
    if (!await Geolocator.isLocationServiceEnabled()) return const NoFix();
    // 优先复用系统刚缓存过且足够精确的位置，避免重复拉起冷 GPS；精度标准与
    // LocationAccuracy.high 一致，不降低定位精度。
    try {
      final cached = await Geolocator.getLastKnownPosition();
      if (cached != null &&
          DateTime.now().difference(cached.timestamp) < _fresh &&
          cached.accuracy <= Located.preciseWithin) {
        return _keep(cached);
      }
    } on Exception {
      // 系统缓存读不到时照常走实时定位。
    }
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 8)),
      );
      return _keep(p);
    } on TimeoutException {
      final p = await Geolocator.getLastKnownPosition();
      if (p != null && DateTime.now().difference(p.timestamp) < const Duration(minutes: 5)) return _keep(p);
      return const NoFix();
    } on Exception {
      return const NoFix();
    }
  }

  static Located _keep(Position p) {
    final fix = Located(wgsToGcj(LngLat(p.longitude, p.latitude)), p.accuracy);
    _last = (fix, DateTime.now());
    return fix;
  }
}

final locationSourceProvider = Provider<LocationSource>(
  (ref) => DeviceLocation(ref.watch(preferencesProvider)),
  name: 'locationSource',
);

/// 每问新建一个（同一问里只弹一次框、只定一次位）。[data] 用来按课表推测位置。
Locator newLocator(Ref ref, AssistantData data, DateTime now) {
  final table = ref.read(campusPlacesProvider.future);
  return Locator(
    source: ref.read(locationSourceProvider),
    places: () => table,
    rankOnCampus: () async => ref.read(locationSettingsProvider).rank,
    lastClassroom: () => lastClassroom(data, now),
  );
}

/// 今天正在上、或下课不到一个半小时的那节课的教室。
Future<String?> lastClassroom(AssistantData data, DateTime now) async {
  final today = DateTime(now.year, now.month, now.day);
  try {
    final days = await data.schedule(today, today);
    final events = [
      for (final d in days)
        for (final e in d.events)
          if (!e.allDay && e.location.isNotEmpty && !e.from.isAfter(now) && now.difference(e.to).inMinutes < 90) e,
    ]..sort((a, b) => b.from.compareTo(a.from));
    return events.firstOrNull?.location;
  } on Object {
    return null;
  }
}

/// 「此刻」算步行时间用的位置：开关打开时，打开 App（回到前台）取一次，不弹权限框。
/// 不精确、不在学校附近时为空，此刻就不写步行时间。
final hereOnOpenProvider = FutureProvider<LngLat?>((ref) async {
  if (!ref.watch(locationSettingsProvider.select((s) => s.walkInNow))) return null;
  final listener = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(listener.dispose);
  final fix = await ref.read(locationSourceProvider).locate(ask: false);
  if (fix is! Located || !fix.precise) return null;
  final table = await ref.read(campusPlacesProvider.future);
  return fix.at.distanceTo(table.center) <= walkNowWithin ? fix.at : null;
}, name: 'hereOnOpen');

/// 离校区中心多远以内才写步行时间（米）。
const walkNowWithin = 2000.0;

/// 从此刻的位置走到 [room]（课表里的教室，如「公共教学二楼2203」）要几分钟，算不出为空。
int? walkToRoom(LngLat? here, CampusPlaces? table, String room) {
  if (here == null || table == null || room.isEmpty) return null;
  final place = table.match(room, limit: 1).firstOrNull;
  return place == null ? null : walkMinutes(here.distanceTo(place.location));
}
