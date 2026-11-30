import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/local_data.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'smartcard.dart';
import 'snapshots.dart';

/// 本机各类数据各占多少字节。每次进「存储空间」页现量，不留着旧数。
final localDataUsageMeasureProvider =
    FutureProvider.autoDispose<Map<LocalDataKind, int>>(
  (ref) => ref.watch(localDataUsageProvider).measure(),
  name: 'localDataUsage',
);

/// 清理缓存，然后让还拿着旧文件的几处重取。
///
/// 头像与卡面照片在内存里留着的是文件或字节：文件删了，卡面再画就会读一个不存在
/// 的文件，所以要让它们重新下。课表这类在内存里的数据照常可看，下次打开时再取。
Future<void> clearLocalData(WidgetRef ref) async {
  await ref.read(identitySwitchProvider).clearCaches();
  ref
    ..invalidate(avatarProvider)
    ..invalidate(cardPhotoProvider)
    ..invalidate(localDataUsageMeasureProvider);
}

/// 只清离线数据（[LocalDataKind.offline]）。内存里已有的照常可看，下次取到再存。
Future<void> clearOfflineData(WidgetRef ref) async {
  await ref.read(snapshotStoreProvider)?.clear();
  ref.invalidate(localDataUsageMeasureProvider);
}
