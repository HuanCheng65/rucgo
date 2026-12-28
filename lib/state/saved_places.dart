/// 常用地点的存取，见 `agent/places/saved_places.dart`。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/places/saved_places.dart';
import 'dependencies.dart';
import 'location.dart' show LocationKeys;
import 'places.dart';
import 'smartcard.dart';

/// 存下的常用地点（宿舍那一项只有外观），按用户排的顺序。
class SavedPlacesNotifier extends Notifier<List<SavedPlace>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  List<SavedPlace> build() => decodeSavedPlaces(ref.watch(preferencesProvider).getString(LocationKeys.saved));

  Future<void> _write(List<SavedPlace> places) async {
    await _prefs.setString(LocationKeys.saved, encodeSavedPlaces(places));
    state = places;
  }

  /// 新加或改写（按 id）。
  Future<void> save(SavedPlace place) async {
    final i = state.indexWhere((p) => p.id == place.id);
    await _write(i < 0 ? [...state, place] : ([...state]..[i] = place));
  }

  /// 删掉一项。交回的函数把它放回原来的位置。
  Future<Future<void> Function()> delete(String id) async {
    final i = state.indexWhere((p) => p.id == id);
    if (i < 0) return () async {};
    final place = state[i];
    await _write([...state]..removeAt(i));
    // 这期间新添加的可能用了同一个编号。
    return () => _write([...state]..insert(
        i.clamp(0, state.length), state.any((p) => p.id == id) ? place.copyWithId(nextId()) : place));
  }

  /// 新一项的编号。
  String nextId() {
    var max = 0;
    for (final p in state) {
      final n = int.tryParse(p.id.replaceFirst('sp', ''));
      if (n != null && n > max) max = n;
    }
    return 'sp${max + 1}';
  }
}

final savedPlacesProvider =
    NotifierProvider<SavedPlacesNotifier, List<SavedPlace>>(SavedPlacesNotifier.new, name: 'savedPlaces');

/// 用的时候的常用地点：宿舍那一项填上绑定的房间（绑定了才有），排在最前；其余照存的顺序。
final resolvedPlacesProvider = FutureProvider<List<SavedPlace>>((ref) async {
  final saved = ref.watch(savedPlacesProvider);
  final look = saved.where((p) => p.isDorm).firstOrNull;
  final others = [for (final p in saved) if (!p.isDorm) p];
  final DormPower power;
  try {
    // 电费绑定一般有缓存；没网又没缓存时不要让 Remi 的一问干等。
    power = await ref.watch(dormPowerProvider.future).timeout(const Duration(seconds: 3));
  } on Object {
    return others;
  }
  final dorm = power.dorm;
  if (dorm == null) return others;
  final table = await ref.watch(campusPlacesProvider.future);
  return [dormPlace(look, building: dorm.building.name, room: dorm.room.number, table: table), ...others];
}, name: 'resolvedPlaces');
