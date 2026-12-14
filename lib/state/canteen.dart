import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/canteen/canteen.dart';
import 'sources.dart';

/// 食堂热度不要登录，也不依赖任何应用级状态，直接构造。测试里覆盖它。
final canteenRepositoryProvider = Provider<CanteenRepository>(
  (ref) {
    final repo = CanteenRepository();
    ref.onDispose(repo.close);
    return repo;
  },
  name: 'canteen',
);

/// 各校区的食堂。校区归属由学校的筛选决定，不从名字里猜。
///
/// 人数半小时一变：过期就不当事实用，没人看就丢，见 [Sources.canteenCampus]。
final canteenCampusProvider = FutureProvider.autoDispose
    .family<CanteenBoard, Campus>(
      (ref, campus) => ref.source(Sources.canteenCampus,
          () => ref.watch(canteenRepositoryProvider).canteens(campus), argument: campus),
      name: Sources.canteenCampus.name,
    );

/// 某个食堂各层的人数。
final canteenFloorsProvider = FutureProvider.autoDispose
    .family<CanteenBoard, String>(
      (ref, canteen) => ref.source(Sources.canteenFloors,
          () => ref.watch(canteenRepositoryProvider).floors(canteen), argument: canteen),
      name: Sources.canteenFloors.name,
    );
