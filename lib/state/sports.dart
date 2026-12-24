import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/sports/sports_repository.dart';
import '../systems/sports/traffic.dart';
import 'dependencies.dart';
import 'sources.dart';
import 'plugged.dart';

/// 体育场馆。签名走会话管理器，所以从它造。
final sportsRepositoryProvider = Provider<SportsRepository>(
  (ref) => SportsRepository(ref.watch(sessionManagerProvider)),
  name: 'sports',
);

/// 装了闸机的几个场地此刻的人流，顺序同 [trafficSites]。
///
/// 现看现用的数：过期就不当事实用，没人看就丢，见 [Sources.venueTraffic]；页面开着
/// 时由页面定时重取。不需要登录，所以不 watch 登录代次。
final venueTrafficProvider = FutureProvider.autoDispose<List<SiteTraffic>>((ref) => ref.plugged(venuesData, null, ref.source(Sources.venueTraffic, () {
  final repo = ref.watch(sportsRepositoryProvider);
  return Future.wait([for (final site in trafficSites) repo.traffic(site)]);
}, plugs: const [venuesData])), name: Sources.venueTraffic.name);
