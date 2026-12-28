import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../plugins/data_services.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/smartcard/smartcard_repository.dart';
import 'dependencies.dart';
import 'plugged.dart';
import 'snapshots.dart';
import 'sources.dart';

/// 校园卡的数据。
///
/// 余额、电量、流水、账单不随页面走：「今天」页的磁贴与校园卡页看的是同一份，
/// 只取一次；进出二级页不重取，下拉刷新或写操作之后才作废。
///
/// 会被外部悄悄改掉的那些（用水码在机器上一用就变「已使用」）是 autoDispose：
/// 关掉那一页就丢，下次打开现取，不拿旧的冒充。
SmartcardRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(smartcardRepositoryProvider);
}

final cardAccountProvider = FutureProvider<CardAccount>(
  (ref) => ref.plugged(
    cardAccountData,
    null,
    ref.source(Sources.cardAccount, () => _repo(ref).account(), snapshot: cardAccountCodec, plugs: const [cardAccountData]),
  ),
  name: Sources.cardAccount.name,
);

/// 卡面上的照片；没有登记照片时是 null。下过一次就存在本机，之后不再联网。
final cardPhotoProvider = FutureProvider<File?>((ref) async {
  final account = await ref.watch(cardAccountProvider.future);
  return _repo(ref).photo(account.serial);
}, name: 'cardPhoto');

/// 绑定的宿舍与它的电量。没绑定时两项都是 null。
class DormPower {
  const DormPower(this.dorm, this.power);

  final MyDorm? dorm;
  final Electricity? power;
}

final dormPowerProvider = FutureProvider<DormPower>((ref) => ref.plugged(dormPowerData, null, ref.source(Sources.dormPower, () async {
  final repo = _repo(ref);
  final store = ref.read(snapshotStoreProvider);
  final now = ref.read(sourceClockProvider)();
  final kept = store == null ? null : await readSnapshot(store, _dormKey, dormCodec);
  if (kept != null && now.difference(kept.fetchedAt) < _dormAge) {
    try {
      return DormPower(kept.value, await repo.electricity(kept.value.building, kept.value.room));
    } on SmartcardRefused {
      // 记着的这间查不了：可能已经换了宿舍，往下重新问。
    }
  }
  final dorm = await repo.myDorm();
  if (dorm == null) {
    await store?.remove(_dormKey);
    return const DormPower(null, null);
  }
  final power = await repo.electricity(dorm.building, dorm.room);
  if (store != null) await writeSnapshot(store, _dormKey, dormCodec, dorm, now);
  return DormPower(dorm, power);
}, snapshot: _dormPowerSnapshot, plugs: const [dormPowerData])), name: Sources.dormPower.name);

/// 绑定的宿舍记一天，这一天里查电量只要一个请求。换绑多在 App 里做，那时用 [forgetDorm]
/// 丢掉；在别处换绑的，隔天或在校园卡页下拉时跟上。
const _dormKey = 'dorm';
const _dormAge = Duration(days: 1);

/// 丢掉记着的宿舍，下次查电量时重新问学校。
Future<void> forgetDorm(WidgetRef ref) async => ref.read(snapshotStoreProvider)?.remove(_dormKey);

final _dormPowerSnapshot = SnapshotCodec<DormPower>(
  encode: (p) => dormPowerCodec.encode((p.dorm, p.power)),
  decode: (json) {
    final (dorm, power) = dormPowerCodec.decode(json);
    return DormPower(dorm, power);
  },
);

/// 缴完电费以后替人盯着到账：电量要过一阵才加上，隔一会儿重取一次，不用人回来下拉。
///
/// 只查电量，与缴费无关。间隔越拉越长，查完这几次就停，之后照数据源的新鲜期来。
class PowerArrival extends Notifier<void> {
  static const _gaps = [Duration(minutes: 1), Duration(minutes: 2), Duration(minutes: 4), Duration(minutes: 8)];

  Timer? _timer;

  @override
  void build() => ref.onDispose(() => _timer?.cancel());

  void watch([int step = 0]) {
    _timer?.cancel();
    if (step == _gaps.length) return;
    _timer = Timer(_gaps[step], () {
      ref.invalidate(dormPowerProvider);
      watch(step + 1);
    });
  }
}

final powerArrivalProvider = NotifierProvider<PowerArrival, void>(PowerArrival.new, name: 'powerArrival');

/// 上次缴成的数：多数人每次缴的都一样，下次打开先选上。只存本机，电量存度数，其余存分。
enum LastFee {
  power,
  net,
  topUp;

  String get key => 'card.lastFee.$name';

  static final keys = {for (final fee in values) fee.key};
}

int? lastFee(WidgetRef ref, LastFee fee) => ref.read(preferencesProvider).getInt(fee.key);

/// 收 [ProviderContainer] 的缘故同 [invalidateBalance]。
void rememberFee(ProviderContainer container, LastFee fee, int value) =>
    unawaited(container.read(preferencesProvider).setInt(fee.key, value));

/// 某个月的流水，键是那个月的头一天与类别。当月只取到今天。
///
/// 校园卡页的「本月」与流水页的第一个月是同一个键，共用一次请求。
///
/// `dependencies` 空着也要写：「添加磁贴」的预览在子容器里把它换成示例，见 `TileSamples`。
final monthTradesProvider =
    FutureProvider.family<List<Trade>, (DateTime, TradeKind)>((ref, key) {
  final (month, kind) = key;
  final now = DateTime.now();
  final end = DateTime(month.year, month.month + 1, 0);
  return ref.plugged(
      cardTradesData,
      key,
      ref.source(
          Sources.monthTrades, () => _repo(ref).trades(from: month, to: end.isAfter(now) ? now : end, kind: kind),
          argument: key, plugs: const [cardTradesData]));
}, name: Sources.monthTrades.name, dependencies: const []);

/// 本月的头一天。
DateTime thisMonth() {
  final now = DateTime.now();
  return DateTime(now.year, now.month);
}

/// 有账单的那几个月，以及它们各自的总额（画走势用）。
class BillOverview {
  const BillOverview({
    required this.months,
    required this.current,
    required this.totals,
  });

  final List<String> months;
  final String current;
  final List<MonthlyTotal> totals;
}

final billOverviewProvider = FutureProvider<BillOverview>((ref) async {
  final repo = _repo(ref);
  final months = await repo.billMonths();
  return BillOverview(
    months: months.months,
    current: months.current,
    totals: await repo.monthlyTotals(months.months),
  );
}, name: 'billOverview');

/// [month] 形如 `2026-11`，见 [billMonthKey]。
///
/// 「这个月花了多少」一律用它的合计：余额磁贴、校园卡页、账单页写的是同一个数。流水里
/// 的支出自己相加，会与学校的账单对不上（2026-12-23 本科同学反馈）。
///
/// `dependencies` 的缘故同 [monthTradesProvider]。
final monthlyBillProvider = FutureProvider.family<MonthlyBill, String>(
  (ref, month) => ref.plugged(
    billData,
    month,
    ref.source(
      Sources.monthlyBill,
      () => _repo(ref).monthlyBill(month),
      argument: month,
      // 只存本月的，「今天」页要用。
      snapshot: month == billMonthKey(thisMonth()) ? _monthlyBillSnapshot : null,
      plugs: const [billData],
    ),
  ),
  name: Sources.monthlyBill.name,
  dependencies: const [],
);

/// 存着的是哪个月的账单写在里面，读到别的月份的当作没有。
final _monthlyBillSnapshot = SnapshotCodec<MonthlyBill>(
  encode: (bill) => {'month': billMonthKey(thisMonth()), 'bill': monthlyBillCodec.encode(bill)},
  decode: (json) {
    final m = json as Map<String, dynamic>;
    if (m['month'] != billMonthKey(thisMonth())) throw FormatException('存着的是 ${m['month']} 的账单');
    return monthlyBillCodec.decode(m['bill']);
  },
);

/// 账单接口认的月份写法，如 `2026-11`。
String billMonthKey(DateTime month) => '${month.year}-${month.month.toString().padLeft(2, '0')}';

/// 今天的用水码，没有为 null。
final waterCodeProvider = FutureProvider.autoDispose<WaterCode?>(
  (ref) => _repo(ref).waterCode(DateTime.now()),
  name: 'waterCode',
);

// 选宿舍用的几张表，只在选的那一页上用。
final dormBuildingsProvider = FutureProvider.autoDispose<List<DormBuilding>>(
  (ref) => _repo(ref).buildings(),
  name: 'dormBuildings',
);

final dormFloorsProvider =
    FutureProvider.autoDispose.family<List<String>, DormBuilding>(
  (ref, building) => _repo(ref).floors(building),
  name: 'dormFloors',
);

final dormRoomsProvider = FutureProvider.autoDispose
    .family<List<DormRoom>, (DormBuilding, String)>(
  (ref, key) => _repo(ref).rooms(key.$1, key.$2),
  name: 'dormRooms',
);

final roomPowerProvider = FutureProvider.autoDispose
    .family<Electricity, (DormBuilding, DormRoom)>(
  (ref, key) => _repo(ref).electricity(key.$1, key.$2),
  name: 'roomPower',
);

/// 钱可能动过之后（付款码页关掉、扫过一次码）作废余额、流水与账单。
///
/// 收 [ProviderContainer] 而不是 `WidgetRef`：作废发生在那一页关掉之后，那时
/// 页面自己的 ref 已经不能用了。
void invalidateBalance(ProviderContainer container) => container
  ..invalidate(cardAccountProvider)
  ..invalidate(monthTradesProvider)
  ..invalidate(billOverviewProvider)
  ..invalidate(monthlyBillProvider);

/// 本机记下的扫一扫与付款码轮询的收发，新的在前。只读本机，不连网。
final exchangeLogProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(smartcardRepositoryProvider).log.all(),
  name: 'exchangeLog',
);

/// 登记在校园卡上的银行卡。只在充值面板上用，关了就丢。
final bankCardsProvider = FutureProvider.autoDispose<BankCards>(
  (ref) => _repo(ref).bankCards(),
  name: 'bankCards',
);

/// 卡的状态，挂失面板上用。挂失、解挂以后作废。
final cardHolderProvider = FutureProvider.autoDispose<CardHolder>(
  (ref) => _repo(ref).cardHolder(),
  name: 'cardHolder',
);

/// 消费限额，限额面板上用。
final cardQuotasProvider = FutureProvider.autoDispose<CardQuotas>(
  (ref) => _repo(ref).quotas(),
  name: 'cardQuotas',
);
