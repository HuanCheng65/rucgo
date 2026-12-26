/// 今天的简报此刻怎样：正在写，还是没写成、因为什么。写好了、不用写的都没有。
///
/// 只记在内存里：打开 App 时没写成的会马上再写一次，这里跟着变。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// [error] 为空是正在写。过了 [until] 就不再补写，也就不用再说。
typedef BriefingStatus = ({DateTime until, Object? error});

final briefingStatusProvider = NotifierProvider<BriefingStatusNotifier, BriefingStatus?>(
  BriefingStatusNotifier.new,
  name: 'briefingStatus',
);

class BriefingStatusNotifier extends Notifier<BriefingStatus?> {
  @override
  BriefingStatus? build() => null;

  /// 跑一次 [write]，途中与没写成时都记着。
  Future<void> track(DateTime until, Future<void> Function() write) async {
    state = (until: until, error: null);
    try {
      await write();
      state = null;
    } on Object catch (error) {
      state = (until: until, error: error);
      rethrow;
    }
  }
}
