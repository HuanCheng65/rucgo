import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import '../../../plugins/switches.dart';
import '../../../l10n/l10n.dart';
import '../../../plugins/points.dart';
import '../../../state/academic.dart';
import '../../../state/booking.dart';
import '../../../state/evaluation.dart';
import '../../../state/grade_watch.dart';
import '../../../state/graduate.dart';
import '../../../state/hall.dart';
import '../../../state/portal.dart';
import '../../../state/repair.dart';
import '../../../state/smartcard.dart';
import '../../../state/sports.dart';
import '../../../state/term_calendar.dart';
import '../../../plugins/kernel.dart';
import '../../../systems/smartcard/smartcard.dart';
import '../../card/pay_code_page.dart';
import '../../card/scan_flow.dart';
import '../../card/trades_page.dart';
import '../../courses/grades_page.dart';
import '../../services/features.dart';
import '../../settings/today_settings_page.dart';
import '../../browser/browser.dart';
import '../../../miniapp/apps.dart';
import '../../../miniapp/tile_view.dart' show miniTileLevel;
import '../../../miniapp/tiles.dart';
import 'tile_contents.dart';
import 'tile_levels.dart';
import 'suggestions_tile.dart';
import 'tile_options.dart';
import 'tile_surface.dart';

/// 磁贴按用户找东西的思路分四类：课、钱、住和场地、办事。
///
/// 只影响磁贴库里怎么分组；画法由各自的 [TileSpec.build] 定。
enum TileCategory { classes, card, campus, affairs, apps }

/// 「今天」页上一块磁贴点了以后要去的、页面之外的地方：切到别的标签页。
class TodayNav {
  const TodayNav({required this.openCard, required this.openTimetable, this.openAssistant});

  final VoidCallback openCard;
  final VoidCallback openTimetable;

  /// 切到 Remi 那一页。磁贴库的预览、自动任务的对话里没有。
  final VoidCallback? openAssistant;
}

/// 网格给磁贴里面用的 [TodayNav]：一块磁贴里有几处各自能点、要去别的标签页时（建议
/// 磁贴的两张卡）从这里拿。磁贴库的预览里没有。
class TodayNavScope extends InheritedWidget {
  const TodayNavScope({super.key, required this.nav, required super.child});

  final TodayNav nav;

  static TodayNav? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TodayNavScope>()?.nav;

  @override
  bool updateShouldNotify(TodayNavScope old) => nav != old.nav;
}

/// 一种磁贴：是什么、能放多大、怎么画、点了去哪。
///
/// 尺寸以格计，宽 1–4、高 1–4。叠放时这一块的大小受各层上下限的交集约束。
class TileSpec {
  const TileSpec({
    required this.id,
    required this.category,
    required this.icon,
    required this.label,
    required this.min,
    required this.max,
    required this.size,
    required this.build,
    required this.open,
    this.level,
    this.options = const [],
    this.settings,
    this.refresh,
  });

  /// 存进布局里的名字。与 [AppFeature.id] 相同的就是同一个功能。
  final String id;
  final TileCategory category;
  final IconData icon;
  final String Function(L10n) label;
  final (int, int) min;
  final (int, int) max;

  /// 新加进来时的大小。
  final (int, int) size;

  final Widget Function(TileExtent extent) build;
  final Future<void> Function(BuildContext context, TodayNav nav) open;

  /// 这块此刻有多要紧，见 [TileLevel]。没有就一直是平常。数据还没到时也是平常：
  /// 不知道的事不该显得要紧。
  final TileLevel Function(Watch watch, TileConfig config)? level;

  /// 这种磁贴能设置什么，见 [TileConfig]。没有就是空的，编辑时点它不弹设置。
  final List<TileOption> options;

  /// 设置不属于这一块、在设置页里的（「建议」，见设置 › 今天）：编辑时点它打开那一页。
  /// 有它就不给 [options]。
  final Future<void> Function(BuildContext context)? settings;

  /// 下拉刷新时重取什么。没有数据的快捷方式没有。
  final TileRefresh Function()? refresh;
}

/// 下拉刷新时一块磁贴要重取的数据。
///
/// 分两份：联网的源头与磁贴画的那一份不一定是同一个 provider。新成绩是从成绩
/// 算出来的，只重算它不会重新联网；反过来，转圈要等的是磁贴画的那一份算完。
class TileRefresh {
  TileRefresh(this.shown, {List<ProviderOrFamily>? roots})
      : roots = roots ?? shown;

  /// 磁贴画的那几个。转圈等它们都有了结果才收起。
  final List<FutureProvider<Object?>> shown;

  /// 真正联网的那几个，丢掉它们取过的结果；从它们算出来的跟着重算。旧值留着，
  /// 新的到了再换上。
  final List<ProviderOrFamily> roots;
}

/// 一块的大小能改到多大多小。叠放时取各层上下限的交集：每一层在这个大小下都要
/// 画得下。
class TileLimits {
  const TileLimits(this.minW, this.minH, this.maxW, this.maxH);

  factory TileLimits.of(Iterable<TileSpec> specs) {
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

AppFeature _feature(String id) => builtinFeatures.firstWhere((f) => f.id == id);

/// 磁贴作为一个功能入口：图标与名字照搬功能登记处，点了打开那个功能。
TileSpec _featureTile(String id, TileCategory category) {
  final f = _feature(id);
  return TileSpec(
    id: id,
    category: category,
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
  required TileCategory category,
  required (int, int) min,
  required (int, int) max,
  required (int, int) size,
  required Widget Function(TileExtent) build,
  required TileRefresh Function() refresh,
  TileLevel Function(Watch watch, TileConfig config)? level,
  List<TileOption> options = const [],
}) {
  final f = _feature(id);
  return TileSpec(
    id: id,
    category: category,
    icon: f.icon,
    label: f.label,
    min: min,
    max: max,
    size: size,
    build: build,
    open: (context, _) => f.open(context),
    level: level,
    options: options,
    refresh: refresh,
  );
}

String _tileId(TileSpec spec) => spec.id;

/// 能放到「今天」页的磁贴：App 自带的（[builtinTiles]），加上每个迷你应用一块。读用
/// `AppEntries`（lib/ui/entries.dart）。
const todayTiles = ListMethod<void, TileSpec>(
  'today.tiles@1',
  id: _tileId,
  policy: ServicePolicy(provide: Trust.user, userIntercept: InterceptMode.none),
);

/// App 自带的一块，写死名字的地方用。
TileSpec builtinTile(String id) => builtinTiles.firstWhere((s) => s.id == id);

final List<TileSpec> builtinTiles = [
  // 两张卡各自能点，整块没有自己要去的地方；下拉刷新重取的是卡背后的源，由页面
  // 按此刻露面的卡去要，见 [shownSuggestions]。
  TileSpec(
    id: 'suggestions',
    category: TileCategory.classes,
    icon: Icons.auto_awesome_rounded,
    label: (l10n) => l10n.tileSuggestions,
    min: (4, 2),
    max: (4, 2),
    size: (4, 2),
    build: (extent) => SuggestionsTile(extent: extent),
    open: (_, _) async {},
    settings: TodaySettingsPage.open,
  ),
  TileSpec(
    id: 'schedule',
    category: TileCategory.classes,
    icon: Icons.schedule_rounded,
    label: (l10n) => l10n.tileSchedule,
    min: (2, 1),
    max: (4, 4),
    size: (4, 3),
    build: (extent) => ScheduleTile(extent: extent),
    open: (_, nav) async => nav.openTimetable(),
    level: scheduleLevel,
    // 课的颜色只读本机缓存的课表，不联网，不在这里。
    refresh: () => TileRefresh([scheduleOutlookProvider]),
  ),
  TileSpec(
    id: 'week',
    category: TileCategory.classes,
    icon: Icons.date_range_rounded,
    label: (l10n) => l10n.tileWeek,
    min: (1, 1),
    max: (4, 4),
    size: (2, 2),
    build: (extent) => WeekTile(extent: extent),
    options: [countdownOption],
    open: (_, nav) async => nav.openTimetable(),
    refresh: () => TileRefresh([termCalendarProvider]),
  ),
  TileSpec(
    id: 'newGrades',
    category: TileCategory.classes,
    icon: Icons.new_releases_rounded,
    label: (l10n) => l10n.tileNewGrades,
    min: (1, 1),
    max: (4, 3),
    size: (2, 2),
    build: (extent) => NewGradesTile(extent: extent),
    open: (context, _) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => AppPages.grades(const GradesPage()))),
    level: newGradesLevel,
    // 研究生与本科各取一处，与成绩页的下拉一样两处都丢掉；没在用的那一处没人
    // 读，不会联网。
    refresh: () => TileRefresh([newGradesProvider],
        roots: [gradesProvider, undergradTranscriptProvider]),
  ),
  TileSpec(
    id: 'weekClasses',
    category: TileCategory.classes,
    icon: Icons.view_week_rounded,
    label: (l10n) => l10n.tileWeekClasses,
    min: (1, 1),
    max: (4, 4),
    size: (4, 2),
    build: (extent) => WeekClassesTile(extent: extent),
    open: (_, nav) async => nav.openTimetable(),
    refresh: () => TileRefresh([weekScheduleProvider]),
  ),
  TileSpec(
    id: 'spending',
    category: TileCategory.card,
    icon: Icons.receipt_long_rounded,
    label: (l10n) => l10n.tileSpending,
    min: (1, 1),
    max: (4, 4),
    size: (2, 2),
    build: (extent) => SpendingTile(extent: extent),
    options: [includeTopUpsOption],
    open: (context, _) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => AppPages.trades(const TradesPage()))),
    refresh: () =>
        TileRefresh([monthTradesProvider((thisMonth(), TradeKind.all))]),
  ),
  _infoTile(
    'reservations',
    category: TileCategory.campus,
    min: (2, 1),
    max: (4, 3),
    size: (4, 1),
    build: (extent) => ReservationsTile(extent: extent),
    level: reservationsLevel,
    refresh: () => TileRefresh([myReservationsProvider]),
  ),
  TileSpec(
    id: 'balance',
    category: TileCategory.card,
    icon: Icons.account_balance_wallet_rounded,
    label: (l10n) => l10n.cardBalance,
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => BalanceTile(extent: extent),
    open: (_, nav) async => nav.openCard(),
    level: balanceLevel,
    options: [balanceAlertOption],
    // 高两格时余额下面写着本月支出，那一份跟着重取。
    refresh: () => TileRefresh([
      cardAccountProvider,
      monthlyBillProvider(billMonthKey(thisMonth())),
    ]),
  ),
  _infoTile(
    'power',
    category: TileCategory.campus,
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => PowerTile(extent: extent),
    level: powerLevel,
    options: [powerAlertOption],
    refresh: () => TileRefresh([dormPowerProvider]),
  ),
  _infoTile(
    'notices',
    category: TileCategory.affairs,
    min: (4, 1),
    max: (4, 4),
    size: (4, 3),
    build: (extent) => NoticesTile(extent: extent),
    level: noticesLevel,
    options: [unreadOnlyOption],
    refresh: () => TileRefresh([noticePreviewProvider]),
  ),
  _infoTile(
    'todos',
    category: TileCategory.classes,
    min: (2, 1),
    max: (4, 3),
    size: (4, 2),
    build: (extent) => TodosTile(extent: extent),
    level: todosLevel,
    refresh: () => TileRefresh([evaluationReminderProvider],
        roots: [evaluationBatchesProvider, evaluationRoundProvider, repairTicketsProvider]),
  ),
  _infoTile(
    'exams',
    category: TileCategory.classes,
    min: (2, 1),
    max: (4, 3),
    size: (2, 2),
    build: (extent) => ExamTile(extent: extent),
    refresh: () => TileRefresh([examsProvider]),
  ),
  // 评教只在期末那三周有事，适合叠在别的磁贴下面：批次开着、还有没提交的课时进入
  // 「注意」，最后三天算紧急。整个评教期「此刻」都提醒，放没放这块都一样。
  _infoTile(
    'evaluation',
    category: TileCategory.classes,
    min: (1, 1),
    max: (4, 3),
    size: (2, 2),
    build: (extent) => EvaluationTile(extent: extent),
    level: evaluationLevel,
    refresh: () => TileRefresh([evaluationReminderProvider],
        roots: [evaluationBatchesProvider, evaluationRoundProvider]),
  ),
  _infoTile(
    'freeRooms',
    category: TileCategory.campus,
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => FreeRoomsTile(extent: extent),
    options: [buildingOption],
    // 学期与大节的时间表不在一天里变，只重取各楼的空闲数。
    refresh: () =>
        TileRefresh([freeRoomsNowProvider], roots: [vacanciesProvider]),
  ),
  _infoTile(
    'sports',
    category: TileCategory.campus,
    min: (1, 1),
    max: (4, 2),
    size: (2, 2),
    build: (extent) => TrafficTile(extent: extent),
    options: [trafficSiteOption],
    refresh: () => TileRefresh([venueTrafficProvider]),
  ),
  _infoTile(
    'applications',
    category: TileCategory.affairs,
    min: (1, 1),
    max: (4, 3),
    size: (2, 2),
    build: (extent) => ApplicationsTile(extent: extent),
    level: applicationsLevel,
    refresh: () => TileRefresh([hallUpdatesProvider, hallApplicationsProvider],
        roots: [hallApplicationsProvider]),
  ),
  _featureTile('grades', TileCategory.classes),
  _featureTile('hall', TileCategory.affairs),
  _featureTile('booking', TileCategory.campus),
  TileSpec(
    id: 'payCode',
    category: TileCategory.card,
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
    category: TileCategory.card,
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
    open: (context, _) => ScanFlow.open(context),
  ),
  _featureTile('waterCode', TileCategory.card),
  _featureTile('repair', TileCategory.campus),
];

final _miniAppTiles = <String, (MiniAppManifest, TileSpec)>{};

/// 迷你应用的磁贴：画的是应用交来的那份（见 tile()），名字是 `app:<id>`。同一份
/// 清单只建一次，应用更新换了清单才重建。
TileSpec miniAppTile(MiniAppManifest app) {
  final cached = _miniAppTiles[app.caller];
  if (cached != null && identical(cached.$1, app)) return cached.$2;
  final spec = _buildMiniAppTile(app);
  _miniAppTiles[app.caller] = (app, spec);
  return spec;
}

TileSpec _buildMiniAppTile(MiniAppManifest app) => TileSpec(
      id: app.caller,
      category: TileCategory.apps,
      icon: app.icon,
      label: (_) => app.name,
      min: (1, 1),
      max: (4, 2),
      size: (2, 2),
      build: (extent) => MiniAppTile(app: app, extent: extent),
      open: (context, _) => openMiniApp(context, app),
      // 轻重写在树根上，各尺寸一样：取哪份都行。
      level: (watch, _) => !PluginSwitches.isOn(app.caller) ? TileLevel.calm : miniTileLevel(watch(miniAppTileProvider(app.caller)).value?.sizes.values.firstOrNull),
    );

/// 应用代替自带的一块磁贴 [old]：名字、能放多大照旧，用户排好的布局不用动。
TileSpec miniAppTileAs(MiniAppManifest app, TileSpec old) {
  final own = miniAppTile(app);
  return TileSpec(
    id: old.id,
    category: old.category,
    icon: own.icon,
    label: own.label,
    min: old.min,
    max: old.max,
    size: old.size,
    build: own.build,
    open: own.open,
    level: own.level,
  );
}

/// 学校服务的快捷方式，名字是「service:编号」。服务有六百多项，不逐一登记，
/// 按编号去服务清单里找。
const _servicePrefix = 'service:';

String serviceTileId(int serviceId) => '$_servicePrefix$serviceId';

/// [id] 是学校服务的快捷方式就给它的磁贴，别的给 null。
TileSpec? serviceTile(String id) {
  if (!id.startsWith(_servicePrefix)) return null;
  final serviceId = int.parse(id.substring(_servicePrefix.length));
  return TileSpec(
    id: id,
    category: TileCategory.affairs,
    icon: Icons.public_rounded,
    label: (l10n) => l10n.tileService,
    min: (1, 1),
    max: (2, 2),
    size: (1, 1),
    build: (extent) => ServiceTile(extent: extent, serviceId: serviceId),
    refresh: () => TileRefresh([serviceAppsProvider]),
    open: (context, _) async {
      final apps = await ProviderScope.containerOf(context, listen: false)
          .read(serviceAppsProvider.future);
      final app = apps.where((a) => a.id == serviceId).firstOrNull;
      // 清单里没有了：磁贴上已经写着「已不在清单里」，点了不做事。
      if (app == null || !context.mounted) return;
      await openInApp(context, app.url, app.name);
    },
  );
}

/// 应用已经删了、布局里还留着的那块。
TileSpec goneAppTile(String id) => TileSpec(
      id: id,
      category: TileCategory.apps,
      icon: Icons.apps_rounded,
      label: (_) => '已删除的迷你应用',
      min: (1, 1),
      max: (4, 2),
      size: (1, 1),
      build: (extent) => IconTile(extent: extent, icon: Icons.apps_rounded, label: '已删除的迷你应用'),
      open: (_, _) async {},
    );
