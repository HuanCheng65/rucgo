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
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/places.dart';
import 'assistant_labels.dart' show travelModeName;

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

    return Container(
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (key != null && points != null && points.length >= 2)
            _RouteMap(key: ValueKey(points.length ^ points.last.hashCode), apiKey: key, points: points),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.toName, style: t.rowTitle),
                if (item.fromName case final String from) Text(l10n.routeFrom(from), style: t.rowMeta),
                if (path != null) ...[
                  Text(distanceText(path.meters.toDouble()), style: t.rowMeta),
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
                if (transit != null) ...[
                  const SizedBox(height: Gap.xs),
                  for (final (i, plan) in transit.plans.take(3).indexed)
                    _PlanTile(plan: plan, open: i == _plan, onTap: () => setState(() => _plan = i)),
                ],
                const SizedBox(height: Gap.m),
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

/// 公交的一个方案：用时、票价、步行距离；展开后逐段列出。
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.s),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_minutes(l10n, plan.seconds), style: t.rowTitle),
                      Text(
                        [
                          if (plan.fee case final String fee) l10n.routeFee(fee),
                          l10n.routeWalk(distanceText(plan.walkMeters.toDouble())),
                          [for (final r in plan.rides) r.line].join('、'),
                        ].join('　'),
                        style: t.rowMeta,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                AnimatedRotation(
                  turns: open ? 0.25 : 0,
                  duration: Motion.enter,
                  curve: Motion.enterCurve,
                  child: Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
                ),
              ],
            ),
          ),
        ),
        RucExpand(
          open: open,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(bottom: Gap.s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final leg in plan.legs) _LegRow(leg: leg),
                if (plan.lastDeparture case final String last)
                  Padding(
                    padding: const EdgeInsets.only(left: 30, top: Gap.xs),
                    child: Text(l10n.routeLast(last), style: t.rowMeta),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _LegRow extends StatelessWidget {
  const _LegRow({required this.leg});

  final TransitLeg leg;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final (icon, title, meta) = switch (leg) {
      WalkLeg(:final meters) => (Icons.directions_walk_rounded, l10n.routeWalk(distanceText(meters.toDouble())), null),
      RideLeg(:final subway, :final line, :final from, :final to, :final stops, :final entrance, :final exit) => (
          subway ? Icons.subway_outlined : Icons.directions_bus_outlined,
          line,
          [
            l10n.routeStops(from, to, stops),
            if (entrance != null) l10n.routeEntrance(entrance),
            if (exit != null) l10n.routeExit(exit),
          ].join('，'),
        ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gap.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: c.textSecondary),
          const SizedBox(width: Gap.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.body),
                if (meta != null) Text(meta, style: t.rowMeta),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
          child: RucSwitcher(child: frame == null ? ColoredBox(key: const ValueKey(0), color: c.surfaceMuted) : child),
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
