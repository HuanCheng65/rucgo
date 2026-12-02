import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/hall_history.dart';

/// 交上去的申请表存在哪，在 `AppServices` 里按应用数据目录给。测试里换成内存里的。
final hallHistoryProvider = Provider<HallHistory>(
  (ref) => throw UnimplementedError('hallHistoryProvider 要在 AppServices 里给'),
  name: 'hallHistory',
);
