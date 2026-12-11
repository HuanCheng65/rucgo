/// 回答里的路线（`rt_`）与天气（`wx_`）。
library;

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../agent/places/amap.dart';
import '../../agent/places/amap_route.dart';
import '../../agent/places/campus_places.dart';
import '../../agent/places/location.dart';
import '../../agent/views.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/places.dart';
import 'assistant_labels.dart' show travelModeName;
import 'place_view.dart' show dimInDark;

const _mapHeight = 160.0;

String _minutes(L10n l10n, int seconds) {
  final m = (seconds / 60).ceil();
  return m < 60 ? l10n.routeMinutes(m) : l10n.routeHours(m ~/ 60, m % 60);
}

/// 步行、骑行、驾车：路线图、用时与距离，方式之间能切换；公交：几个方案，点开看每一段。
class RouteView extends ConsumerStatefulWidget {
  const RouteView({super.key, required this.item});

  final RouteItem item;

  @override
  ConsumerState<RouteView> createState() => _RouteViewState();
}

class _RouteViewState extends ConsumerState<RouteView> {
  var _path = 0;
  var _plan = 0;

  RouteItem get item => widget.item;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final key = ref.watch(amapKeyProvider).value;
    final transit = item.transit;
    final path = item.paths.isEmpty ? null : item.paths[_path];
    final points = transit != null ? transit.plans[_plan.clamp(0, transit.plans.length - 1)].points : path?.points;
    final mode = transit != null ? TravelMode.transit : path!.mode;

    final single = item.paths.length == 1;
    return Container(
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 公交跨半个城，整张图上看不清哪一段坐什么，不放图（同原型）。
          if (transit == null && key != null && points != null && points.length >= 2)
            _RouteMap(key: ValueKey(points.length ^ points.last.hashCode), apiKey: key, points: points),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.toName, style: t.rowTitle),
                if (item.fromName case final String from) Text(l10n.routeFrom(from), style: t.rowMeta),
                if (path != null) ...[
                  Text(
                    single
                        ? '${travelModeName(l10n, path.mode)} ${_minutes(l10n, path.seconds)}，${distanceText(path.meters.toDouble())}'
                        : distanceText(path.meters.toDouble()),
                    style: t.rowMeta,
                  ),
                  if (!single) ...[
                    const SizedBox(height: Gap.m),
                    Wrap(
                      spacing: Gap.s,
                      runSpacing: Gap.s,
                      children: [
                        for (final (i, p) in item.paths.indexed)
                          RucChip(
                            label: '${travelModeName(l10n, p.mode)} ${_minutes(l10n, p.seconds)}',
                            selected: i == _path,
                            muted: true,
                            onPressed: () => setState(() => _path = i),
                          ),
                      ],
                    ),
                  ],
                ],
                if (transit != null) ...[
                  const SizedBox(height: Gap.s),
                  for (final (i, plan) in transit.plans.take(3).indexed) ...[
                    if (i > 0) Divider(height: 0.5, thickness: 0.5, color: c.border),
                    _PlanTile(plan: plan, open: i == _plan, onTap: () => setState(() => _plan = i)),
                  ],
                ],
                SizedBox(height: transit != null ? Gap.s : Gap.m),
                RucButton(
                  label: l10n.routeNavigate,
                  icon: Icons.navigation_outlined,
                  primary: true,
                  onPressed: () => openRoute(item, mode),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 公交的一个方案。收起时一行用时与票价、一行线路色块；展开后是按站排的时间线。
class _PlanTile extends StatelessWidget {
  const _PlanTile({required this.plan, required this.open, required this.onTap});

  final TransitPlan plan;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final rides = plan.rides.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(_minutes(l10n, plan.seconds), style: t.rowTitle)),
                    if (plan.fee case final String fee) Text(l10n.routeFee(fee), style: t.rowMeta),
                  ],
                ),
                const SizedBox(height: Gap.s),
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: Gap.xs,
                        runSpacing: Gap.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final (i, r) in rides.indexed) ...[
                            if (i > 0) Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
                            _LineBadge(ride: r),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: Gap.s),
                    Text(l10n.routeWalk(distanceText(plan.walkMeters.toDouble())), style: t.rowMeta),
                  ],
                ),
              ],
            ),
          ),
        ),
        RucExpand(
          open: open,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(bottom: Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final leg in plan.legs)
                  switch (leg) {
                    WalkLeg(:final meters) => _WalkRow(meters: meters),
                    final RideLeg ride => _RideBlock(ride: ride),
                  },
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 线路名去掉「地铁」二字：「地铁4号线大兴线」写「4号线大兴线」，色块里放得下。
String _shortLine(String line) => line.startsWith('地铁') ? line.substring(2) : line;

/// 北京地铁各线的标准色，按线路名里的关键字认。认不出的（公交）用正文色。
Color? subwayColor(String line) {
  const colors = {
    '大兴机场': Color(0xFF004A9F),
    '首都机场': Color(0xFFA29BBB),
    '大兴线': Color(0xFF008E9C),
    '房山': Color(0xFFE46022),
    '燕房': Color(0xFFE46022),
    '亦庄': Color(0xFFE40077),
    '昌平': Color(0xFFDE82B2),
    '西郊': Color(0xFFE50619),
    'S1': Color(0xFFA45A2A),
    '11号线': Color(0xFFED796B),
    '12号线': Color(0xFF9C5B2A),
    '13号线': Color(0xFFD9A500),
    '14号线': Color(0xFFD5A7A1),
    '15号线': Color(0xFF5B2C68),
    '16号线': Color(0xFF76A32E),
    '17号线': Color(0xFF00A9A9),
    '19号线': Color(0xFFD6ABC1),
    '10号线': Color(0xFF009BC0),
    '1号线': Color(0xFFC23A30),
    '2号线': Color(0xFF006098),
    '4号线': Color(0xFF008E9C),
    '5号线': Color(0xFFA6217F),
    '6号线': Color(0xFFD29700),
    '7号线': Color(0xFFF6C582),
    '8号线': Color(0xFF009B6B),
    '9号线': Color(0xFF8FC31F),
  };
  for (final MapEntry(:key, :value) in colors.entries) {
    if (line.contains(key)) return value;
  }
  return null;
}

/// 一段车的色块：地铁用线路色，公交用中性底。
class _LineBadge extends StatelessWidget {
  const _LineBadge({required this.ride});

  final RideLeg ride;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = ride.subway ? subwayColor(ride.line) : null;
    final light = color == null || color.computeLuminance() > 0.45;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 2),
      decoration: ShapeDecoration(color: color ?? c.surfaceMuted, shape: rucShape(Radii.inner)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(ride.subway ? Icons.subway_outlined : Icons.directions_bus_outlined,
              size: 14, color: light ? c.textPrimary : Colors.white),
          const SizedBox(width: 4),
          Text(
            _shortLine(ride.line),
            style: context.type.badge.copyWith(color: light && color == null ? c.textPrimary : (light ? const Color(0xFF161413) : Colors.white)),
          ),
        ],
      ),
    );
  }
}

/// 时间线左边一栏的宽度：圆点与竖线居中在这里。
const _rail = 20.0;

/// 换乘之间走的一小段：虚线旁一行字。
class _WalkRow extends StatelessWidget {
  const _WalkRow({required this.meters});

  final int meters;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = L10n.of(context);
    return SizedBox(
      height: 28,
      child: Row(
        children: [
          SizedBox(
            width: _rail,
            child: Center(child: CustomPaint(size: const Size(2, 28), painter: _Dots(c.textTertiary))),
          ),
          const SizedBox(width: Gap.m),
          Icon(Icons.directions_walk_rounded, size: 14, color: c.textTertiary),
          const SizedBox(width: 4),
          Text(l10n.routeWalk(distanceText(meters.toDouble())), style: context.type.rowMeta),
        ],
      ),
    );
  }
}

/// 坐一段车：上车站、线路与站数、下车站，左边是线路色的竖线。
class _RideBlock extends StatelessWidget {
  const _RideBlock({required this.ride});

  final RideLeg ride;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final color = (ride.subway ? subwayColor(ride.line) : null) ?? c.textSecondary;
    Widget stop(String name, String? door) => Row(
          children: [
            SizedBox(
              width: _rail,
              child: Center(
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: c.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 2.5),
                  ),
                ),
              ),
            ),
            const SizedBox(width: Gap.m),
            Expanded(child: Text(name, style: t.rowTitle)),
            if (door != null) Text(door, style: t.rowMeta),
          ],
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        stop(ride.from, ride.entrance == null ? null : l10n.routeEntrance(ride.entrance!)),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: _rail, child: Center(child: Container(width: 4, color: color))),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.s),
                  child: Text(
                    [
                      if (ride.toward case final String to) l10n.routeToward(_shortLine(ride.line), to) else _shortLine(ride.line),
                      l10n.routeStopCount(ride.stops),
                      if (ride.lastAt case final String last) l10n.routeLast(last),
                    ].join('　'),
                    style: t.rowMeta,
                  ),
                ),
              ),
            ],
          ),
        ),
        stop(ride.to, ride.exit == null ? null : l10n.routeExit(ride.exit!)),
      ],
    );
  }
}

class _Dots extends CustomPainter {
  const _Dots(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var y = 3.0; y < size.height; y += 6) {
      canvas.drawCircle(Offset(size.width / 2, y), 1.2, paint);
    }
  }

  @override
  bool shouldRepaint(_Dots old) => old.color != color;
}

/// 画着路线的静态地图，取不到就不显示。
class _RouteMap extends StatelessWidget {
  const _RouteMap({super.key, required this.apiKey, required this.points});

  final String apiKey;
  final List<LngLat> points;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth.clamp(100.0, 512.0).round();
      final url = amapRouteMap(apiKey, points, width: width, height: _mapHeight.round());
      return Image.network(
        url.toString(),
        height: _mapHeight,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, sync) => SizedBox(
          height: _mapHeight,
          child: RucSwitcher(child: frame == null ? ColoredBox(key: const ValueKey(0), color: c.surfaceMuted) : dimInDark(context, child)),
        ),
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    });
  }
}

/// 在高德里开这条路线：安卓上先拉起高德 App，没装再开网页。从用户位置出发时不给起点，
/// 高德自己定位。
Future<void> openRoute(RouteItem item, TravelMode mode) async {
  final from = item.fromName == null ? null : (item.from, item.fromName!);
  if (Platform.isAndroid) {
    try {
      if (await launchUrl(amapAppRoute(item.to, item.toName, mode: mode, from: from),
          mode: LaunchMode.externalApplication)) {
        return;
      }
    } on Object {
      // 没装高德：往下开网页。
    }
  }
  await launchUrl(amapRoute(item.to, item.toName, mode: mode, from: from), mode: LaunchMode.externalApplication);
}

/// 天气卡：此刻的温度与天气，下面几天各一行。
class WeatherView extends StatelessWidget {
  const WeatherView({super.key, required this.item, required this.today});

  final WeatherItem item;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final w = item.weather;
    String day(DateTime d) => switch (DateTime(d.year, d.month, d.day).difference(today).inDays) {
          0 => l10n.weatherToday,
          1 => l10n.weatherTomorrow,
          _ => l10n.weatherWeekday(d),
        };
    return Container(
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (w.now case final now?)
            Row(
              children: [
                Icon(weatherIcon(now.weather), size: 40, color: c.textPrimary),
                const SizedBox(width: Gap.l),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${now.temperature}°', style: t.figureXL),
                      Text(
                        [now.weather, if (now.humidity != null) l10n.weatherHumidity(now.humidity!), w.area].join('　'),
                        style: t.rowMeta,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          const SizedBox(height: Gap.s),
          for (final d in w.days)
            Container(
              constraints: const BoxConstraints(minHeight: 44),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border, width: 0.5))),
              child: Row(
                children: [
                  SizedBox(width: 52, child: Text(day(d.date), style: t.body)),
                  Icon(weatherIcon(d.dayWeather), size: 18, color: c.textSecondary),
                  const SizedBox(width: Gap.s),
                  Expanded(
                    child: Text(
                      d.dayWeather == d.nightWeather ? d.dayWeather : l10n.weatherTurns(d.dayWeather, d.nightWeather),
                      style: t.rowMeta,
                    ),
                  ),
                  Text('${d.low}° / ${d.high}°', style: t.body),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 高德天气现象换成图标：按字面里的关键字。
IconData weatherIcon(String weather) {
  if (weather.contains('雪')) return Icons.ac_unit_rounded;
  if (weather.contains('雷')) return Icons.thunderstorm_outlined;
  if (weather.contains('雨')) return Icons.umbrella_outlined;
  if (weather.contains('雾') || weather.contains('霾') || weather.contains('沙') || weather.contains('尘')) {
    return Icons.foggy;
  }
  if (weather.contains('阴') || weather.contains('云')) return Icons.cloud_outlined;
  if (weather.contains('晴')) return Icons.wb_sunny_outlined;
  return Icons.thermostat_outlined;
}
