import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/systems/cache.dart';

/// 只记在内存里的快照。
class MemorySnapshots implements SnapshotStore {
  final files = <String, Cached<Object?>>{};

  @override
  Future<Cached<Object?>?> read(String key) async => files[key];

  @override
  Future<void> write(String key, Object? body, {required DateTime at}) async =>
      files[key] = Cached(value: body, fetchedAt: at);

  @override
  Future<void> remove(String key) async => files.remove(key);

  @override
  Future<void> clear() async => files.clear();
}
