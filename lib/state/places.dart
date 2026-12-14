/// 查地点用的：校内地点表与用户填的高德 Key。
library;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/places/amap.dart';
import '../agent/places/campus_places.dart';
import 'assistant.dart' show secretStoreProvider;
import 'saved_places.dart';

/// 安全存储里的键。高德 Key 由用户自己填，不打包开发者的：免费额度不够，也不合规。
abstract final class AmapKeys {
  static const key = 'amap.key';
}

/// 校内地点表，打包在应用里。
final campusPlacesProvider = FutureProvider<CampusPlaces>(
  (ref) async => CampusPlaces.parse(await rootBundle.loadString('assets/agent/campus_places.json')),
  name: 'campusPlaces',
);

final amapKeyProvider = AsyncNotifierProvider<AmapKeyNotifier, String?>(AmapKeyNotifier.new, name: 'amapKey');

class AmapKeyNotifier extends AsyncNotifier<String?> {
  @override
  Future<String?> build() async {
    final key = await ref.watch(secretStoreProvider).read(AmapKeys.key);
    return key == null || key.isEmpty ? null : key;
  }

  Future<void> save(String? key) async {
    final value = key?.trim();
    await ref.read(secretStoreProvider).write(AmapKeys.key, value);
    state = AsyncData(value == null || value.isEmpty ? null : value);
  }
}

/// 给 place_search 的：每次用时现取，设置里改了 Key 下一问就生效。
final placeSourceProvider = Provider<PlaceSource>((ref) {
  final secrets = ref.watch(secretStoreProvider);
  final table = ref.watch(campusPlacesProvider.future);
  return PlaceSource(
    table: () => table,
    amapKey: () async {
      final key = await secrets.read(AmapKeys.key);
      return key == null || key.isEmpty ? null : key;
    },
    saved: () => ref.read(resolvedPlacesProvider.future),
    remember: (place) async {
      final notifier = ref.read(savedPlacesProvider.notifier);
      final stored = place.id.isEmpty ? place.copyWithId(notifier.nextId()) : place;
      await notifier.save(stored);
      return stored;
    },
  );
}, name: 'placeSource');

final _amapDioProvider = Provider<Dio>((ref) {
  final dio = AmapClient.createDio();
  ref.onDispose(dio.close);
  return dio;
}, name: 'amapDio');

/// 复用高德底层连接池的客户端工厂：输入联想、设置测连与助手工具共享同一个 [Dio]。
final amapClientFactoryProvider = Provider<AmapClient Function(String key)>((ref) {
  final dio = ref.watch(_amapDioProvider);
  return (key) => AmapClient(key, dio: dio);
}, name: 'amapClientFactory');
