import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/sports/sports_repository.dart';
import '../systems/sports/traffic.dart';
import 'dependencies.dart';

/// 体育场馆。签名走会话管理器，所以从它造。
final sportsRepositoryProvider = Provider<SportsRepository>(
  (ref) => SportsRepository(ref.watch(sessionManagerProvider)),
  name: 'sports',
);

/// 装了闸机的几个场地此刻的人流，顺序同 [trafficSites]。
///
/// 现看现用的数：离开页面就丢，下次打开现取；页面开着时由页面定时重取。不需要
/// 登录，所以不 watch 登录代次。
final venueTrafficProvider = FutureProvider.autoDispose<List<SiteTraffic>>((ref) {
  final repo = ref.watch(sportsRepositoryProvider);
  return Future.wait([for (final site in trafficSites) repo.traffic(site)]);
}, name: 'venueTraffic');
