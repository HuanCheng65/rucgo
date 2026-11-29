import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/finance/finance_repository.dart';
import 'dependencies.dart';

/// 收入页与缴费页看到的那一份，两页共用。
///
/// 与 [AsyncValue] 不同，「屏幕上那一份」与「最近一次刷新的结果」是分开的两件事：
/// 校外打开时，上次存下的那份要画出来，同时要说这次没能更新。合成一个状态就只能
/// 在两者之间二选一。课表页是同一个写法。
class FinanceView {
  const FinanceView({this.record, this.refresh, this.refreshing = false});

  /// 屏幕上那一份，可能来自缓存。一份都还没有时为 null。
  final FinanceRecord? record;

  /// 最近一次**跑完**的刷新：null 是还没跑完过，[AsyncData] 是成功，[AsyncError]
  /// 是失败。正在跑的那一次不算数。
  final AsyncValue<void>? refresh;

  final bool refreshing;

  /// 屏幕上那份不是这次刷新取回来的。
  bool get stale => record != null && refresh is AsyncError;
}

final financeProvider =
    NotifierProvider<FinanceNotifier, FinanceView>(FinanceNotifier.new,
        name: 'finance');

class FinanceNotifier extends Notifier<FinanceView> {
  @override
  FinanceView build() {
    ref.watch(signInEpochProvider);
    Future.microtask(load);
    return const FinanceView(refreshing: true);
  }

  FinanceRepository get _repo => ref.read(financeRepositoryProvider);

  /// 先把存着的那份画出来，再联网要新的。
  Future<void> load() async {
    state = FinanceView(
        record: state.record, refresh: state.refresh, refreshing: true);

    // 缓存读不出来不算「没有缓存」，那是真出了错，照常显示出来。
    if (state.record == null) {
      final cached = await AsyncValue.guard(_repo.cached);
      if (!ref.mounted) return;
      switch (cached) {
        case AsyncData(:final value):
          state = FinanceView(record: value, refreshing: true);
        case AsyncError(:final error, :final stackTrace):
          state = FinanceView(
              refresh: AsyncError(error, stackTrace), refreshing: true);
        case AsyncLoading():
          break;
      }
    }

    final fresh = await AsyncValue.guard(_repo.fetch);
    if (!ref.mounted) return;
    state = switch (fresh) {
      AsyncData(:final value) =>
        FinanceView(record: value, refresh: const AsyncData(null)),
      AsyncError(:final error, :final stackTrace) => FinanceView(
          record: state.record, refresh: AsyncError(error, stackTrace)),
      AsyncLoading() => state,
    };
  }
}
