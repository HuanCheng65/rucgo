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
///   「有人重新看」而再试；点「重试」、下拉刷新不受限制。因为连不上而失败的，网络恢复
///   时提前重试，见 [SourceLedger.networkBack]。
///
/// 变化不快的几样（日程、余额、电量、成绩、考试、评教、申请、活动积分）连同取到的
/// 时刻落盘，冷启动先读盘：没过期就不发请求，过期了先给旧的再补，见 `snapshots.dart`。
/// 其余只在内存里，进程没了就从头取。
///
/// 「过期的比没有更坏」的（通知、预约、食堂热度、空教室，见 [Source.staleIsWorse]）
/// 过期以后：原来的页面里照旧先画旧的再补；替别处说话的地方（「今天」页的此刻与建议）
/// 用 [SourceLedger.inHand] 判断，过期就当没有。没人看了也不再留着它。
library;

import 'dart:async';
import 'dart:developer' as developer;

import 'package:dio/dio.dart' show DioException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderBase;

import '../net/http_client.dart' show isOffline;
import '../net/request_log.dart';
import '../plugins/kernel.dart' show Service;
import 'dependencies.dart';
import 'plugins.dart' show serviceRevisionProvider;
import 'snapshots.dart';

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
  /// 日程页翻到的别的周。本周用 [weekSchedule]。
  static const scheduleWeek = Source('scheduleWeek', Duration(hours: 6));
  static const notices = Source('noticePreview', Duration(minutes: 15), staleIsWorse: true);
  /// 通知列表的各页，连同搜索与筛选得来的。
  static const noticePage = Source('noticePage', Duration(minutes: 15), staleIsWorse: true);
  static const noticeFilters = Source('noticeFilters', Duration(days: 1));
  /// 发出来的通知很少再改，定得长：看到一半重取，正文会从头排一遍。没人看了、过期了就放掉。
  static const noticeDetail = Source('noticeDetail', Duration(days: 1), staleIsWorse: true);
  static const serviceApps = Source('serviceApps', Duration(days: 1));
  static const termCalendar = Source('termCalendar', Duration(days: 1));

  // 校园卡
  static const cardAccount = Source('cardAccount', Duration(minutes: 15));
  static const dormPower = Source('dormPower', Duration(minutes: 15));
  static const monthTrades = Source('monthTrades', Duration(minutes: 15));
  static const monthlyBill = Source('monthlyBill', Duration(minutes: 15));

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
  static const activityTypeNames = Source('activityTypeNames', Duration(days: 1));
  static const activityCampuses = Source('activityCampuses', Duration(days: 1));
  static const activitySearch = Source('activitySearch', Duration(minutes: 15));
  static const activityHistory = Source('activityHistory', Duration(hours: 1));
  static const activityDetail = Source('activityDetail', Duration(minutes: 15));
  /// 能不能报随名额变，放久了会把报满的说成还能报。
  static const activityRegistration = Source('activityRegistration', Duration(minutes: 1), staleIsWorse: true);

  // 办事
  static const hallApplications = Source('hallApplications', Duration(hours: 1));
  static const repairTickets = Source('repairTickets', Duration(hours: 1));
  static const visitorBookings = Source('visitorBookings', Duration(hours: 1));

  // 图书馆
  static const libraryLoans = Source('libraryLoans', Duration(hours: 6));
  // 校医院
  static const hospitalBoard = Source('hospitalBoard', Duration(minutes: 5), staleIsWorse: true);
  static const hospitalBookings = Source('hospitalBookings', Duration(hours: 1));
  static const hospitalRecords = Source('hospitalRecords', Duration(hours: 6));

  // 财务
  /// 只管隔多久去财务系统看一次，取到的在 `finance.dart` 的 financeProvider 里。
  static const feesCheck = Source('feesCheck', Duration(hours: 6));

  // 我的课程
  static const courseMails = Source('courseMails', Duration(minutes: 15));
  static const obe = Source('obe', Duration(minutes: 30));

  // 场地
  static const reservations = Source('myReservations', Duration(minutes: 15), staleIsWorse: true);
  static const roomTerm = Source('roomTerm', Duration(days: 1));
  static const vacancies = Source('vacancies', Duration(minutes: 5), staleIsWorse: true);
  static const venueTraffic = Source('venueTraffic', Duration(minutes: 5), staleIsWorse: true);
  static const canteenCampus = Source('canteenCampus', Duration(minutes: 5), staleIsWorse: true);
  static const canteenFloors = Source('canteenFloors', Duration(minutes: 5), staleIsWorse: true);
}

/// [times] 里在 [now] 之后最早的那个；都过了是 null。给数据源算「下一个时间点」用。
DateTime? nextAfter(Iterable<DateTime> times, DateTime now) {
  DateTime? next;
  for (final t in times) {
    if (t.isAfter(now) && (next == null || t.isBefore(next))) next = t;
  }
  return next;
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

  /// 这个进程里读过它的快照没有。只在头一回读：之后手上的比盘上的新。
  bool restored = false;

  /// 手上的是盘上读出来的，还没联网取过。
  bool fromDisk = false;

  /// 数据自己说的下一个时间点（预约开始或结束、评教截止、考试结束）：到了就算过期，
  /// 不管新鲜期还剩多少。没有是 null。
  DateTime? expiresAt;

  /// 上一次失败是连不上（[isOffline]）：网络回来时不等退避，见 [SourceLedger.networkBack]。
  bool offline = false;

  /// 连不上的是哪个主机，失败时一共发出过多少个请求（[RequestLog.sent]）。
  String? offlineHost;
  int failedAfter = 0;

  /// 这一轮失败里，已经因为别的主机有回应提前重试过一次。取到就清掉。
  bool nudged = false;

  /// 上一次取到的原样，和当时插件的版次（见 [SourceRef.source] 的 plugs）。
  Object? value;
  String? plugged;

  /// 正在取的那一次。
  Future<Object?>? fetching;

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
    // 不另装网络状态的插件：哪个请求拿到了回应，就是网络回来了。
    final back = requestLog.answers.listen(networkBack);
    ref.onDispose(() {
      _alive = false;
      back.cancel();
    });
    return 0;
  }

  _Entry? _of(ProviderBase<Object?> provider) => _entries[(provider.name ?? '', provider.argument)];

  /// 从没取到过、上一次取失败了（手上那份是失败之前的）、过了新鲜期、或者到了数据
  /// 自己说的时间点（[_Entry.expiresAt]）。
  bool _stale(_Entry e) {
    final at = e.fetchedAt;
    final now = _now();
    return at == null ||
        e.failures > 0 ||
        !now.isBefore(at.add(e.source.maxAge)) ||
        (e.expiresAt != null && !now.isBefore(e.expiresAt!));
  }

  /// 失败以后等多久再试：30 秒起，每次翻倍，不超过新鲜期。
  Duration _backoff(_Entry e) {
    final wait = const Duration(seconds: 30) * (1 << (e.failures - 1).clamp(0, 16));
    return wait < e.source.maxAge ? wait : e.source.maxAge;
  }

  /// 失败以后还在退避。
  bool _backingOff(_Entry e) {
    final at = e.failedAt;
    if (e.failures == 0 || at == null) return false;
    return _now().isBefore(at.add(_backoff(e)));
  }

  /// 取到过、而且没过期。没在这里记过的（不是数据源，或者测试里换掉了）是 false。
  bool isFresh(ProviderBase<Object?> provider) => switch (_of(provider)) {
        final e? => !_stale(e),
        null => false,
      };

  /// 手上那份是什么时候取到的（盘上的快照是当初取到的时刻）。没记过是 null。
  DateTime? fetchedAt(ProviderBase<Object?> provider) => _of(provider)?.fetchedAt;

  /// 正在取。
  bool isLoading(ProviderBase<Object?> provider) => _of(provider)?.loading ?? false;

  /// 手上的是从盘上读出来的、已经过期的快照：还要联网补一次。
  bool staleFromDisk(ProviderBase<Object?> provider) => switch (_of(provider)) {
        final e? => e.fromDisk && _stale(e),
        null => false,
      };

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

  /// 有主机回应了：因为连不上而失败的，看它说不说明那边也通了，是就不再退避，有人看着的
  /// 立刻重试。
  ///
  /// 连不上的就是它，或者它刚才也连不上：网络恢复了。别的主机一直好好的，说明多半是那一个
  /// 网站自己坏了，它回应多少次都不作数；只在头一次提前试一次，断网时没碰过这个主机的靠它
  /// 恢复。失败之前就发出的请求，回应来得再晚也说明不了什么。
  void networkBack(HostAnswer answer) {
    for (final e in _entries.values) {
      if (!e.offline || e.failures == 0 || e.loading || answer.sent <= e.failedAfter) continue;
      if (answer.recovered || answer.host == e.offlineHost) {
        e
          ..failures = 0
          ..offline = false;
      } else if (e.nudged) {
        continue;
      } else {
        e.nudged = true;
      }
      e.failedAt = null;
      final r = e.ref;
      if (r != null && r.mounted && !r.isPaused) r.invalidateSelf();
    }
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
  ///
  /// 给了 [snapshot] 的落盘（见 `snapshots.dart`），磁盘上的名字是 [snapshotKey]，
  /// 默认是源的名字。冷启动时这个源第一次取：先读盘，没过期就直接用，不发请求；过期
  /// 了先把旧的给出去，画完再补一次。取到新的就写回盘上。
  ///
  /// 交回的是学校给的原样，插件的改动由调用处接着套（[PluggedRef.plugged]）。[plugs] 写会套哪几个
  /// 服务：那几个的插件变了，这个 provider 重算，但不为此联网，用手上那份原样再套一遍。
  /// [local] 是本机会改的另一份（看过哪些通知），它变了也一样；要与 [plugs] 一起给。
  Future<T> source<T>(
    Source source,
    Future<T> Function() fetch, {
    Object? argument,
    SnapshotCodec<T>? snapshot,
    String? snapshotKey,
    DateTime? Function(T value)? expiresAt,
    List<Service> plugs = const [],
    Object? local,
  }) async {
    final ledger = read(sourceLedgerProvider.notifier);
    final store = snapshot == null ? null : read(snapshotStoreProvider);
    final diskKey = snapshotKey ?? source.name;
    // 读盘的那一趟不调 [fetch]，也就不会 watch 到登录代次：这里替它 watch，重新登录
    // 以后照样重取。
    if (store != null || plugs.isNotEmpty) watch(signInEpochProvider);
    final revisions = [for (final s in plugs) watch(serviceRevisionProvider(s)), ?local].join(',');
    final entry = ledger._enter(source, argument);
    // 只是插件变了：上一次取到的还新鲜就用它，正在取的等它取完。
    final replug = entry.plugged != null && entry.plugged != revisions;
    entry.plugged = plugs.isEmpty ? null : revisions;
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
    // 到了数据自己说的时间点：有人看着就补一次；没人看着，下次再看时按过期处理。
    Timer? due;
    void watchDue(T value) {
      final at = expiresAt?.call(value);
      entry.expiresAt = at;
      due?.cancel();
      if (at == null) return;
      final delay = at.difference(ledger._now());
      if (delay <= Duration.zero) return;
      due = Timer(delay, () {
        if (self.mounted && entry.ref == self && !self.isPaused && !entry.loading) self.invalidateSelf();
      });
    }

    // 连不上而失败的，退避到了自己再试一次（有人看着时）。
    Timer? retry;
    onDispose(() {
      due?.cancel();
      retry?.cancel();
      expiry?.cancel();
      if (entry.ref == self) {
        entry.ref = null;
        entry.loading = false;
      }
    });

    entry.loading = true;
    try {
      if (store != null && !entry.restored) {
        entry.restored = true;
        final cached = await readSnapshot(store, diskKey, snapshot!);
        if (cached != null && mounted) {
          entry
            ..fetchedAt = cached.fetchedAt
            ..value = plugs.isEmpty ? null : cached.value
            ..fromDisk = true;
          watchDue(cached.value);
          if (ledger._stale(entry)) {
            // 先把旧的给出去；等这一帧把它画上，再补一次。重取时旧值一直留着。
            Timer.run(() {
              if (self.mounted && entry.ref == self) self.invalidateSelf();
            });
          }
          return cached.value;
        }
      }
      if (replug && entry.fetching == null && !ledger._stale(entry)) {
        if (entry.value case final T value) {
          watchDue(value);
          return value;
        }
      }
      final running = replug ? entry.fetching : null;
      final fetching = running ?? fetch();
      if (plugs.isNotEmpty) entry.fetching = fetching;
      final T value;
      try {
        value = await fetching as T;
      } finally {
        if (identical(entry.fetching, fetching)) entry.fetching = null;
      }
      if (mounted) {
        final at = ledger._now();
        if (plugs.isNotEmpty) entry.value = value;
        entry
          ..fetchedAt = at
          ..fromDisk = false
          ..failures = 0
          ..failedAt = null
          ..offline = false
          ..nudged = false;
        watchDue(value);
        if (store != null) {
          unawaited(
            writeSnapshot(store, diskKey, snapshot!, value, at).catchError((Object e) {
              developer.log('写快照 $diskKey 失败：$e', name: 'sources');
            }),
          );
        }
      }
      return value;
    } catch (error) {
      if (mounted) {
        entry
          ..failures += 1
          ..failedAt = ledger._now()
          ..offline = isOffline(error)
          ..offlineHost = error is DioException ? error.requestOptions.uri.host : null
          ..failedAfter = requestLog.sent;
        if (entry.offline) {
          retry = Timer(ledger._backoff(entry), () {
            if (self.mounted && entry.ref == self && !self.isPaused && !entry.loading) self.invalidateSelf();
          });
        }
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

/// 要一份新鲜的 [provider]：没过期、或者正在取，就用手上的（等它取完）；否则作废、
/// 再等它取完。autoDispose 的那些（预约）要有人听着才不会取到一半就被丢掉，所以
/// 听着等。
Future<T> freshOf<T>(ProviderContainer c, FutureProvider<T> provider) async {
  final ledger = c.read(sourceLedgerProvider.notifier);
  Future<T> settle() async {
    if (!ledger.isFresh(provider) && !ledger.isLoading(provider)) c.invalidate(provider);
    final sub = c.listen(provider.future, (_, _) {});
    try {
      return await sub.read();
    } finally {
      sub.close();
    }
  }

  final value = await settle();
  // 头一回取，给出来的可能是盘上的旧快照（过期了的先给旧的，见 [SourceRef.source]）：
  // 要的是新的，再取一次。
  return ledger.staleFromDisk(provider) ? settle() : value;
}
