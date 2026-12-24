import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../net/http_client.dart' show isOffline;
import '../plugins/record_services.dart' show financeData;
import '../systems/finance/finance.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/portal/identity.dart' show StudyLevel;
import 'dependencies.dart';
import 'identity.dart';
import 'plugged.dart';
import 'plugins.dart' show serviceRevisionProvider;
import 'sources.dart';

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
    _loading = null;
    _school = null;
    // 插件变了：用手上那份学校的原样再套一遍，不联网。
    ref.listen(serviceRevisionProvider(financeData), (_, _) async {
      final school = _school;
      if (school == null) return;
      final record = await _plugged(school);
      if (!ref.mounted || !identical(school, _school)) return;
      state = FinanceView(record: record, refresh: state.refresh, refreshing: state.refreshing);
    });
    Future.microtask(() => load(maxAge: Sources.feesCheck.maxAge));
    return const FinanceView(refreshing: true);
  }

  FinanceRepository get _repo => ref.read(financeRepositoryProvider);

  /// 学校给的原样；[FinanceView.record] 是套过插件的。
  FinanceRecord? _school;

  Future<FinanceRecord> _plugged(FinanceRecord school) => ref.pluggedOnce(financeData, null, Future.value(school));

  /// 正在跑的那一次。几处同时要，合成一次。
  Future<void>? _loading;

  /// 正在跑的那一次已经在联网了。
  bool _online = false;

  /// 先把存着的那份画出来，再联网要新的。给了 [maxAge] 时，手上那份在这么久以内取的就不联网。
  Future<void> load({Duration? maxAge}) {
    if (_loading case final running?) {
      if (maxAge != null || _online) return running;
      // 那一次可能用存着的就够了，这一次一定要新的。
      return running.then((_) => ref.mounted ? load() : null);
    }
    late final Future<void> run;
    _online = false;
    run = _load(maxAge).whenComplete(() {
      if (identical(_loading, run)) _loading = null;
    });
    return _loading = run;
  }

  Future<void> _load(Duration? maxAge) async {
    state = FinanceView(
        record: state.record, refresh: state.refresh, refreshing: true);

    // 缓存读不出来不算「没有缓存」，那是真出了错，照常显示出来。
    if (state.record == null) {
      final cached = await AsyncValue.guard(() async {
        final cached = _school = await _repo.cached();
        return cached == null ? null : await _plugged(cached);
      });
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

    if (state.record case final record? when maxAge != null) {
      final age = ref.read(sourceClockProvider)().difference(record.fetchedAt);
      if (!age.isNegative && age < maxAge) {
        state = FinanceView(record: record, refresh: const AsyncData(null));
        return;
      }
    }

    _online = true;
    final fresh = await AsyncValue.guard(() async => _plugged(_school = await _repo.fetch()));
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

/// 有人看着待办时，隔一阵去财务系统看一次交了没有。没取到就抛，好让新鲜度那边退避。
final _feesCheckProvider = FutureProvider.autoDispose<void>(
  (ref) => ref.source(Sources.feesCheck, () async {
    ref.watch(signInEpochProvider);
    // 这里还在建造途中，不许改别的 provider 的状态，等到下一个微任务。
    await Future<void>.value();
    if (!ref.mounted) return;
    await ref.read(financeProvider.notifier).load(maxAge: Sources.feesCheck.maxAge);
    if (ref.mounted) {
      if (ref.read(financeProvider).refresh case AsyncError(:final error, :final stackTrace)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
  }),
  name: Sources.feesCheck.name,
);

/// 已经到缴纳时间、还没交清的费用。只有学生有，别的身份不去取。
///
/// 财务系统只有校园网里连得上：连不上时用上次存下的，一次都没取到过就当没有——在校外
/// 这是常态，不算出错。
final owedFeesProvider = Provider.autoDispose<AsyncValue<List<FeeItem>>>((ref) {
  final (known, level) = ref.watch(accountProvider.select((a) => (!a.isLoading || a.hasValue, a.value?.current.level)));
  if (!known) return const AsyncLoading();
  if (level != StudyLevel.undergraduate && level != StudyLevel.graduate) return const AsyncData([]);
  ref.watch(_feesCheckProvider);
  final view = ref.watch(financeProvider);
  final now = DateTime.now();
  return switch (view) {
    FinanceView(:final record?) => AsyncData([
        for (final f in record.fees)
          if (f.owed > 0 && f.payableBy(now)) f,
      ]),
    FinanceView(refreshing: true) => const AsyncLoading(),
    FinanceView(refresh: AsyncError(:final error, :final stackTrace))
        when error is! CampusNetworkOnly && !isOffline(error) =>
      AsyncError(error, stackTrace),
    _ => const AsyncData([]),
  };
}, name: 'owedFees');
