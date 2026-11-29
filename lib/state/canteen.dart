import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/canteen/canteen.dart';

/// 食堂热度不要登录，也不依赖任何应用级状态，直接构造。测试里覆盖它。
final canteenRepositoryProvider = Provider<CanteenRepository>(
  (ref) => CanteenRepository(),
  name: 'canteen',
);

/// 各校区的食堂。校区归属由学校的筛选决定，不从名字里猜。
///
/// 人数半小时一变，离开这一页就丢，下次打开现取。
final canteenCampusProvider = FutureProvider.autoDispose
    .family<CanteenBoard, Campus>(
      (ref, campus) => ref.watch(canteenRepositoryProvider).canteens(campus),
      name: 'canteenCampus',
    );

/// 某个食堂各层的人数。
final canteenFloorsProvider = FutureProvider.autoDispose
    .family<CanteenBoard, String>(
      (ref, canteen) => ref.watch(canteenRepositoryProvider).floors(canteen),
      name: 'canteenFloors',
    );
