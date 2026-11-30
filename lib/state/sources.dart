/// 数据源的新鲜度：取回来的东西多久算旧，旧了怎么办。
///
/// 每个联网取数的 provider（数据源）在开头声明自己的 [Source]，取数经 [SourceRef.source]：
///
/// - **没过期就用手上的。**结果留在内存里（`autoDispose` 的也留，见下），再有人看时
///   不发请求。
/// - **过期了先画旧的，再补一次**（stale-while-revalidate）。补的时机是有人重新看它：
///   页面重新打开、标签页切回来（Riverpod 的 `onResume`）、App 回到前台
///   （[SourceLedger.revalidate]）。重取时 Riverpod 把旧值留在加载中的状态里，界面
///   一直有东西可画。
/// - **同一时刻同一个源只有一次请求。**一个 provider 本来就只有一份在取；后台刷新
///   遇到正在取的，等它，不另起一次。
/// - **失败了退避。**失败后隔 30 秒、1 分钟、2 分钟……（不超过新鲜期）才会因为
///   「有人重新看」而再试；点「重试」、下拉刷新不受限制。
///
/// 只记在内存里：进程没了就从头取。磁盘缓存另有门槛，见 `systems/cache.dart`。
///
/// 「过期的比没有更坏」的（通知、预约、食堂热度、空教室，见 [Source.staleIsWorse]）
/// 过期以后：原来的页面里照旧先画旧的再补；替别处说话的地方（「今天」页的此刻与建议）
/// 用 [SourceLedger.inHand] 判断，过期就当没有。没人看了也不再留着它。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderBase;

import 'dependencies.dart';

/// 一个数据源：叫什么、多久算旧。
class Source {
  const Source(this.name, this.maxAge, {this.staleIsWorse = false});

  /// 与 provider 的 `name` 相同：外面按 provider 找它的记录，靠的就是这个名字。
  final String name;
  final Duration maxAge;

  /// 过期的比没有更坏：过期以后不替别处当事实说，没人看就不留。
  final bool staleIsWorse;
}

/// 各数据源的新鲜度。数值按数据变化的快慢定。
abstract final class Sources {
  // 门户
  /// 「今天剩下的课」在取的时候按当时的时刻算好，放久了会把上完的课当成下一节。
  static const schedule = Source('scheduleOutlook', Duration(hours: 1));
  static const weekSchedule = Source('weekSchedule', Duration(hours: 6));
  static const notices = Source('noticePreview', Duration(minutes: 15), staleIsWorse: true);
  static const serviceApps = Source('serviceApps', Duration(days: 1));
  static const termCalendar = Source('termCalendar', Duration(days: 1));

  // 校园卡
  static const cardAccount = Source('cardAccount', Duration(minutes: 15));
  static const dormPower = Source('dormPower', Duration(minutes: 15));
  static const monthTrades = Source('monthTrades', Duration(minutes: 15));

  // 成绩、考试、评教、学分
  static const grades = Source('grades', Duration(hours: 6));
  static const undergradTranscript = Source('undergradTranscript', Duration(hours: 6));
  static const exams = Source('exams', Duration(hours: 6));
  static const evaluationBatches = Source('evaluationBatches', Duration(hours: 6));
  static const evaluationRound = Source('evaluationRound', Duration(hours: 6));
  static const creditProgress = Source('creditProgress', Duration(hours: 6));

  // 学务中心
  static const upcomingActivities = Source('upcomingActivities', Duration(hours: 6));
  static const joinedActivities = Source('joinedActivities', Duration(hours: 6));
  static const scoreBreakdown = Source('scoreBreakdown', Duration(hours: 6));

  // 办事
  static const hallApplications = Source('hallApplications', Duration(hours: 1));
  static const repairTickets = Source('repairTickets', Duration(hours: 1));
  static const visitorBookings = Source('visitorBookings', Duration(hours: 1));

  // 场地
  static const reservations = Source('myReservations', Duration(minutes: 15), staleIsWorse: true);
  static const roomTerm = Source('roomTerm', Duration(days: 1));
  static const vacancies = Source('vacancies', Duration(minutes: 5), staleIsWorse: true);
  static const venueTraffic = Source('venueTraffic', Duration(minutes: 5), staleIsWorse: true);
  static const canteenCampus = Source('canteenCampus', Duration(minutes: 5), staleIsWorse: true);
  static const canteenFloors = Source('canteenFloors', Duration(minutes: 5), staleIsWorse: true);
}

/// 此刻。测试里换成可以拨的钟。
final sourceClockProvider = Provider<DateTime Function()>((ref) => DateTime.now, name: 'sourceClock');

/// 一个源（一个 provider，family 的话是其中一个参数）的记录。
class _Entry {
  _Entry(this.source);

  final Source source;

  /// 上一次取到的时候。从没取到过是 null。
  DateTime? fetchedAt;

  /// 连着失败了几次、最后一次在什么时候。取到一次就清零。
  int failures = 0;
  DateTime? failedAt;

  /// 正在取。
  bool loading = false;

  /// 当前这一次取数的 ref。provider 重建或销毁以后换掉或清空。
  Ref? ref;
}

/// 各数据源的记录。按身份记：换了身份（[signInEpochProvider] 变了）整本重来。
///
/// 状态是一个版本号：哪个源取到了、失败了就加一。替别处说话的地方 watch 它，手上
/// 的东西变了就重新判断。
class SourceLedger extends Notifier<int> {
  final _entries = <(String, Object?), _Entry>{};

  /// 记下来，不在用到时去读：用到它的地方有 provider 的生命周期回调，那里不许读别的
  /// provider。
  late DateTime Function() _now;

  /// 换身份、容器销毁时为 false，见 [_changed]。
  bool _alive = false;

  @override
  int build() {
    ref.watch(signInEpochProvider);
    _now = ref.watch(sourceClockProvider);
    _entries.clear();
    _alive = true;
    ref.onDispose(() => _alive = false);
    return 0;
  }

  _Entry? _of(ProviderBase<Object?> provider) => _entries[(provider.name ?? '', provider.argument)];

  /// 从没取到过、上一次取失败了（手上那份是失败之前的）、或者过了新鲜期。
  bool _stale(_Entry e) {
    final at = e.fetchedAt;
    return at == null || e.failures > 0 || !_now().isBefore(at.add(e.source.maxAge));
  }

  /// 失败以后还在退避：30 秒起，每次翻倍，不超过新鲜期。
  bool _backingOff(_Entry e) {
    final at = e.failedAt;
    if (e.failures == 0 || at == null) return false;
    final wait = const Duration(seconds: 30) * (1 << (e.failures - 1).clamp(0, 16));
    final cap = e.source.maxAge;
    return _now().isBefore(at.add(wait < cap ? wait : cap));
  }

  /// 取到过、而且没过期。没在这里记过的（不是数据源，或者测试里换掉了）是 false。
  bool isFresh(ProviderBase<Object?> provider) => switch (_of(provider)) {
        final e? => !_stale(e),
        null => false,
      };

  /// 正在取。
  bool isLoading(ProviderBase<Object?> provider) => _of(provider)?.loading ?? false;

  /// 手上有、可以替别处当事实说的：[provider] 已经建出来、有值，而且如果它是
  /// 「过期的比没有更坏」的源，还没过期。
  ///
  /// 给了 [within] 时另按它算：上一次取到在这么久以内就算，不管新鲜期，也不管之后
  /// 有没有重取失败。给变化慢、旧值仍可信的源（余额、电量）用。
  ///
  /// 只看，不取：[provider] 没建出来时不会因为这一问去建它。从别的源算出来的
  /// provider 没有自己的记录，只看有没有值。
  bool inHand(FutureProvider<Object?> provider, {Duration? within}) {
    if (!ref.read(provider.exists)) return false;
    if (!ref.read(provider).hasValue) return false;
    final e = _of(provider);
    if (e == null) return true;
    if (within != null) {
      final at = e.fetchedAt;
      return at != null && _now().isBefore(at.add(within));
    }
    return !e.source.staleIsWorse || !_stale(e);
  }

  /// 有人看着、已经过期、没在退避的，各补一次。App 回到前台时调。
  void revalidate() {
    for (final e in _entries.values) {
      final r = e.ref;
      if (r == null || !r.mounted || r.isPaused) continue;
      if (!e.loading && _stale(e) && !_backingOff(e)) r.invalidateSelf();
    }
  }

  _Entry _enter(Source source, Object? argument) =>
      _entries[(source.name, argument)] ??= _Entry(source);

  /// 记下有源取到了、失败了。挪到微任务里：取数当场就失败（还没 await 就抛）时，
  /// 这里还在那个 provider 的建造途中，那时改别的 provider 会被 Riverpod 拦下，盖住
  /// 原本的错误。
  void _changed() => scheduleMicrotask(() {
        if (_alive) state++;
      });
}

final sourceLedgerProvider = NotifierProvider<SourceLedger, int>(SourceLedger.new, name: 'sourceLedger');

extension SourceRef on Ref {
  /// 照 [source] 的新鲜度取数。数据源的 provider 一开头就调它（在任何 await 之前），
  /// family 的把参数传进 [argument]。
  Future<T> source<T>(Source source, Future<T> Function() fetch, {Object? argument}) async {
    final ledger = read(sourceLedgerProvider.notifier);
    final entry = ledger._enter(source, argument);
    final self = this;
    entry.ref = self;

    // 结果留在内存里，不随页面离开就丢；「过期的比没有更坏」的过期又没人看时放掉。
    final link = keepAlive();
    Timer? expiry;
    if (source.staleIsWorse) {
      void release() {
        if (self.mounted && self.isPaused && ledger._stale(entry)) link.close();
      }

      onCancel(release);
      expiry = Timer(source.maxAge, release);
    }

    // 又有人看了：过期就补一次。等这一刻的建造过去再动：页面正在建的时候不能让
    // provider 重建。
    onResume(() => scheduleMicrotask(() {
          if (!self.mounted || entry.ref != self) return;
          if (!entry.loading && ledger._stale(entry) && !ledger._backingOff(entry)) {
            self.invalidateSelf();
          }
        }));
    onDispose(() {
      expiry?.cancel();
      if (entry.ref == self) {
        entry.ref = null;
        entry.loading = false;
      }
    });

    entry.loading = true;
    try {
      final value = await fetch();
      if (mounted) {
        entry
          ..fetchedAt = ledger._now()
          ..failures = 0
          ..failedAt = null;
      }
      return value;
    } catch (_) {
      if (mounted) {
        entry
          ..failures += 1
          ..failedAt = ledger._now();
      }
      rethrow;
    } finally {
      if (mounted) {
        entry.loading = false;
        ledger._changed();
      }
    }
  }
}
