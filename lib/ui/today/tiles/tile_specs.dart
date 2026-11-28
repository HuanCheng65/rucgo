import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../net/http_client.dart';
import '../../../state/booking.dart';
import '../../../state/smartcard.dart';
import '../../card/pay_code_page.dart';
import '../../card/scan_page.dart';
import '../../services/features.dart';
import '../upcoming_reservations.dart';
import 'tile_contents.dart';
import 'tile_surface.dart';

/// 磁贴分三种：看信息的、进一个功能的、做一件事的。
///
/// 只影响「添加磁贴」里怎么分组；画法由各自的 [TileSpec.build] 定。
enum TileKind { info, feature, action }

/// 「今天」页上一块磁贴点了以后要去的、页面之外的地方：切到别的标签页。
class TodayNav {
  const TodayNav({required this.openCard, required this.openTimetable});

  final VoidCallback openCard;
  final VoidCallback openTimetable;
}

/// 一种磁贴：是什么、能放多大、怎么画、点了去哪。
///
/// 尺寸以格计，宽 1–4、高 1–4。叠放时这一块的大小受各层上下限的交集约束。
class TileSpec {
  const TileSpec({
    required this.id,
    required this.kind,
    required this.icon,
    required this.label,
    required this.min,
    required this.max,
    required this.size,
    required this.build,
    required this.open,
    this.hidden,
  });

  /// 存进布局里的名字。与 [AppFeature.id] 相同的就是同一个功能。
  final String id;
  final TileKind kind;
  final IconData icon;
  final String Function(L10n) label;
  final (int, int) min;
  final (int, int) max;

  /// 新加进来时的大小。
  final (int, int) size;

  final Widget Function(TileExtent extent) build;
  final Future<void> Function(BuildContext context, TodayNav nav) open;

  /// 看的时候这块要不要收起来：没有要去的预约、当前身份用不了校园卡时，不摆一块写着
  /// 「暂无」的空磁贴，下面的往上补。编辑时照常显示，好让人挪它、删它。
  final bool Function(WidgetRef ref)? hidden;
}

/// 一块的大小能改到多大多小。叠放时取各层上下限的交集：每一层在这个大小下都要
/// 画得下。
class TileLimits {
  const TileLimits(this.minW, this.minH, this.maxW, this.maxH);

  factory TileLimits.of(List<String> members) {
    final specs = members.map(tileSpec);
    int most(Iterable<int> v) => v.reduce((a, b) => a > b ? a : b);
    int least(Iterable<int> v) => v.reduce((a, b) => a < b ? a : b);
    return TileLimits(
      most(specs.map((s) => s.min.$1)),
      most(specs.map((s) => s.min.$2)),
      least(specs.map((s) => s.max.$1)),
      least(specs.map((s) => s.max.$2)),
    );
  }

  final int minW;
  final int minH;
  final int maxW;
  final int maxH;
}

AppFeature _feature(String id) => features.firstWhere((f) => f.id == id);

/// 磁贴作为一个功能入口：图标与名字照搬功能登记处，点了打开那个功能。
TileSpec _featureTile(String id, TileKind kind) {
  final f = _feature(id);
  return TileSpec(
    id: id,
    kind: kind,
    icon: f.icon,
    label: f.label,
    min: (1, 1),
    max: (2, 2),
    size: (1, 1),
    build: (extent) => Builder(
      builder: (context) =>
          IconTile(extent: extent, icon: f.icon, label: f.label(L10n.of(context))),
    ),
    open: (context, _) => f.open(context),
  );
}

/// 有信息可看的功能：图标、名字、打开方式照搬功能登记处，内容自己画。
TileSpec _infoTile(
  String id, {
  required (int, int) min,
  required (int, int) max,
  required (int, int) size,
  required Widget Function(TileExtent) build,
  bool Function(WidgetRef ref)? hidden,
}) {
  final f = _feature(id);
  return TileSpec(
    id: id,
    kind: TileKind.info,
    icon: f.icon,
    label: f.label,
    min: min,
    max: max,
    size: size,
    build: build,
    open: (context, _) => f.open(context),
    hidden: hidden,
  );
}

bool _cardDenied(WidgetRef ref) {
  final account = ref.watch(cardAccountProvider);
  return account.error is AccessDenied && !account.isLoading;
}

/// 所有能放到「今天」页的磁贴。
final List<TileSpec> tileSpecs = [
  TileSpec(
    id: 'schedule',
    kind: TileKind.info,
    icon: Icons.schedule_rounded,
    label: (l10n) => l10n.tileSchedule,
    min: (2, 1),
    max: (4, 4),
    size: (4, 3),
    build: (extent) => ScheduleTile(extent: extent),
    open: (_, nav) async => nav.openTimetable(),
  ),
  _infoTile(
    'reservations',
    min: (2, 1),
    max: (4, 3),
    size: (4, 2),
    build: (extent) => ReservationsTile(extent: extent),
    hidden: (ref) {
      final records = ref.watch(myReservationsProvider);
      if (records.isLoading) return false;
      if (records.error is AccessDenied) return true;
      return records.hasValue && upcomingReservations(records.requireValue).isEmpty;
    },
  ),
  TileSpec(
    id: 'balance',
    kind: TileKind.info,
    icon: Icons.account_balance_wallet_outlined,
    label: (l10n) => l10n.cardBalance,
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => BalanceTile(extent: extent),
    open: (_, nav) async => nav.openCard(),
    hidden: _cardDenied,
  ),
  _infoTile(
    'power',
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => PowerTile(extent: extent),
    hidden: _cardDenied,
  ),
  _infoTile(
    'notices',
    min: (4, 1),
    max: (4, 4),
    size: (4, 3),
    build: (extent) => NoticesTile(extent: extent),
  ),
  _infoTile(
    'exams',
    min: (2, 1),
    max: (4, 3),
    size: (2, 2),
    build: (extent) => ExamTile(extent: extent),
  ),
  _infoTile(
    'freeRooms',
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => FreeRoomsTile(extent: extent),
  ),
  _featureTile('grades', TileKind.feature),
  _featureTile('booking', TileKind.feature),
  TileSpec(
    id: 'payCode',
    kind: TileKind.action,
    icon: Icons.qr_code_2_rounded,
    label: (l10n) => l10n.cardPayCode,
    min: (1, 1),
    max: (2, 2),
    size: (1, 1),
    build: (extent) => Builder(
      builder: (context) => IconTile(
          extent: extent,
          icon: Icons.qr_code_2_rounded,
          label: L10n.of(context).cardPayCode),
    ),
    open: (context, _) => PayCodePage.open(context),
  ),
  TileSpec(
    id: 'scan',
    kind: TileKind.action,
    icon: Icons.qr_code_scanner_rounded,
    label: (l10n) => l10n.cardScan,
    min: (1, 1),
    max: (2, 2),
    size: (1, 1),
    build: (extent) => Builder(
      builder: (context) => IconTile(
          extent: extent,
          icon: Icons.qr_code_scanner_rounded,
          label: L10n.of(context).cardScan),
    ),
    open: (context, _) => ScanPage.open(context),
  ),
  _featureTile('waterCode', TileKind.action),
];

/// 按名字找磁贴。存下来的布局里出现了没有的名字，说明存的东西坏了，直接报错。
TileSpec tileSpec(String id) => tileSpecs.firstWhere(
      (s) => s.id == id,
      orElse: () => throw StateError('布局里有一块不认识的磁贴「$id」'),
    );
