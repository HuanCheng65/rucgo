import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/sports.dart';
import '../../state/sources.dart';
import '../../systems/sports/traffic.dart';
import '../async_view.dart';
import '../browser/browser.dart';

/// 体育场馆：装了闸机的几个场地此刻有多少人，下面是去预约场地的入口。
///
/// 主角是人数：来这一页多半是想知道现在去健身房、游泳馆挤不挤。只写人数，不写
/// 「拥挤」「空闲」：接口不给满员人数，自己定一条线就是替学校编规则。
///
/// 现看现用的数，页面开着时每 5 分钟重取一次、回到前台时重取一次；离开就丢。
class SportsPage extends ConsumerStatefulWidget {
  const SportsPage({super.key});

  /// 网页上的场地预约。
  static final bookingUrl = Uri.parse('https://cgyy.ruc.edu.cn/venue/');

  @override
  ConsumerState<SportsPage> createState() => _SportsPageState();
}

class _SportsPageState extends ConsumerState<SportsPage> {
  /// 人流是闸机实时计的，开着页面看一会儿就该变。
  static const _every = Duration(minutes: 5);

  Timer? _timer;
  late final AppLifecycleListener _lifecycle;

  /// 这一次的数是什么时候取到的。
  DateTime? _updated;

  /// 从上一次取到算起，满 [_every] 就重取；已经满了的，App 回到前台时统一补（见
  /// [SourceLedger.revalidate]），这里不另取。
  void _startTimer() {
    _timer?.cancel();
    final age = switch (ref.read(sourceLedgerProvider.notifier).fetchedAt(venueTrafficProvider)) {
      final at? => ref.read(sourceClockProvider)().difference(at),
      null => Duration.zero,
    };
    final rest = _every - age;
    _timer = Timer(rest > Duration.zero ? rest : _every, () {
      ref.invalidate(venueTrafficProvider);
      _timer = Timer.periodic(_every, (_) => ref.invalidate(venueTrafficProvider));
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void initState() {
    super.initState();
    _startTimer();
    _lifecycle = AppLifecycleListener(
      onHide: _stopTimer,
      onPause: _stopTimer,
      onResume: _startTimer,
    );
  }

  @override
  void dispose() {
    _stopTimer();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(venueTrafficProvider);
    await ref.read(venueTrafficProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    ref.listen(venueTrafficProvider, (_, next) {
      if (next case AsyncData()) setState(() => _updated = DateTime.now());
    });
    final updated = _updated;

    Widget label(String text, [String? trailing]) => Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset + Gap.xs, Gap.m - 2),
          child: Row(
            children: [
              Expanded(child: Text(text, style: t.label)),
              RucSwitcher(
                alignment: Alignment.centerRight,
                child: trailing == null
                    ? const SizedBox.shrink()
                    : Text(trailing, key: ValueKey(trailing), style: t.rowMeta.copyWith(color: c.textTertiary)),
              ),
            ],
          ),
        );

    return Scaffold(
      body: RucPage(
        title: l10n.sportsTitle,
        onRefresh: _refresh,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          label(l10n.sportsTrafficLabel, updated == null ? null : l10n.sportsUpdatedAt(_clock(updated))),
          RucAsync(
            resize: true,
            value: ref.watch(venueTrafficProvider),
            onRetry: () => ref.invalidate(venueTrafficProvider),
            data: (list) => Column(
              children: [
                for (final (i, traffic) in list.indexed)
                  RucGroupedItem(
                    first: i == 0,
                    last: i == list.length - 1,
                    child: PluginWrap.item(
                      point: venueItem,
                      data: traffic,
                      onOpen: () => _TrafficSheet.open(context, traffic),
                      builder: (_, item) => _TrafficRow(
                        item: item,
                        traffic: traffic,
                        onTap: () => _TrafficSheet.open(context, traffic),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          label(l10n.sportsBookingLabel),
          RucGroupedItem(
            first: true,
            last: true,
            child: RucListRow(
              title: l10n.sportsBookVenue,
              trailing: Icon(Icons.north_east_rounded, size: 20, color: c.textTertiary),
              onTap: () => openInApp(context, SportsPage.bookingUrl, l10n.sportsBookVenue),
            ),
          ),
        ],
      ),
    );
  }
}

String _clock(DateTime at) =>
    '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

/// 一行：场地名与今日人次在左，今天逐小时的小柱在中，此刻在馆人数在右。
class _TrafficRow extends StatelessWidget {
  const _TrafficRow({required this.item, required this.traffic, required this.onTap});

  /// 应用改的、加的。
  final PluginItem<SiteTraffic> item;

  final SiteTraffic traffic;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final inside = traffic.inside;
    final today = traffic.today;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  item.withAfterTitle(Text(
                    item.text('site', traffic.site.name),
                    style: item.title(t.rowTitle),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )),
                  Text(
                    [
                      item.text('venue', traffic.site.venue),
                      today == null ? l10n.sportsNoEntriesToday : l10n.sportsTodayEntries(today),
                    ].join(' · '),
                    style: t.rowMeta.copyWith(color: c.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  item.belowInfo(),
                ],
              ),
            ),
            const SizedBox(width: Gap.m),
            SizedBox(
              width: 72,
              height: 26,
              child: ExcludeSemantics(child: _HourBars(hours: traffic.hours, now: DateTime.now().hour)),
            ),
            const SizedBox(width: Gap.m),
            SizedBox(
              width: 52,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  RucSwitcher(
                    alignment: Alignment.centerRight,
                    child: inside == null
                        ? Text('—', style: t.figureM)
                        : RucNumberText('$inside', value: inside, textAlign: TextAlign.end, style: t.figureM),
                  ),
                  Text(l10n.sportsInside, style: t.cellMeta),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 开馆时段里的逐小时进馆人次（6 点到 22 点），此刻那一小时用深一档的颜色。
class _HourBars extends StatelessWidget {
  const _HourBars({required this.hours, required this.now, this.labels = false});

  final Map<int, TrafficCount> hours;
  final int now;
  final bool labels;

  static const first = 6;
  static const last = 22;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = c.courses[_tintSlot];
    return CustomPaint(
      painter: _BarsPainter(
        values: [for (var h = first; h <= last; h++) hours[h]?.inNum ?? 0],
        highlight: now - first,
        fill: tint.surface,
        strong: tint.text,
        labels: labels ? {for (final h in const [6, 9, 12, 15, 18, 21]) h - first: '$h'} : const {},
        labelStyle: context.type.cellMeta.copyWith(color: c.textTertiary),
      ),
    );
  }
}

/// 柱子用课程色板里那一档蓝：与别处的类别色分开，深浅主题都跟着变。
const _tintSlot = 12;

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.values,
    required this.highlight,
    required this.fill,
    required this.strong,
    required this.labels,
    required this.labelStyle,
    this.valueStyle,
  });

  final List<int> values;
  final int highlight;
  final Color fill;
  final Color strong;

  /// 柱下的刻度：第几根 → 文字。
  final Map<int, String> labels;
  final TextStyle labelStyle;

  /// 给了就把数写在柱顶。
  final TextStyle? valueStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final labelHeight = labels.isEmpty ? 0.0 : 16.0;
    final valueHeight = valueStyle == null ? 0.0 : 14.0;
    final chart = size.height - labelHeight - valueHeight;
    final max = values.fold<int>(1, (a, b) => a > b ? a : b);
    final slot = size.width / values.length;
    final bar = slot * 0.64;
    for (final (i, v) in values.indexed) {
      final h = v == 0 ? 0.0 : (v / max * chart).clamp(2.0, chart);
      final x = i * slot + (slot - bar) / 2;
      final top = valueHeight + chart - h;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, top, bar, h), const Radius.circular(2)),
        Paint()..color = i == highlight ? strong : fill,
      );
      if (valueStyle case final style? when v > 0) {
        _text(canvas, '$v', style, Offset(i * slot + slot / 2, top - 13));
      }
      if (labels[i] case final label?) {
        _text(canvas, label, labelStyle, Offset(i * slot + slot / 2, size.height - labelHeight + 2));
      }
    }
  }

  void _text(Canvas canvas, String text, TextStyle style, Offset topCenter) {
    final painter = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr)
      ..layout();
    painter.paint(canvas, topCenter - Offset(painter.width / 2, 0));
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.values != values || old.highlight != highlight || old.fill != fill || old.strong != strong;
}

/// 一个场地的详情：此刻在馆、今日人次，今天逐小时与前几天每天的人次。
class _TrafficSheet extends StatelessWidget {
  const _TrafficSheet({required this.traffic});

  final SiteTraffic traffic;

  static Future<void> open(BuildContext context, SiteTraffic traffic) => showRucSheet<void>(
        context: context,
        builder: (_) => _TrafficSheet(traffic: traffic),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final tint = c.courses[_tintSlot];
    final inside = traffic.inside;
    final weekday = DateFormat.E(l10n.localeName);

    Widget chartLabel(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, Gap.l, Gap.s, Gap.s),
          child: Text(text, style: t.label),
        );

    return RucSheetFrame(
      title: traffic.site.name,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.s),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(TextSpan(children: [
                    TextSpan(text: inside == null ? '—' : '$inside', style: t.figureL),
                    if (inside != null) TextSpan(text: ' ${l10n.sportsPeopleUnit}', style: t.unit),
                  ])),
                  Text(l10n.sportsInsideNow, style: t.rowMeta.copyWith(color: c.textSecondary)),
                ],
              ),
              const SizedBox(width: Gap.xl),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(traffic.today == null ? '—' : '${traffic.today}', style: t.figureM),
                  Text(l10n.sportsTodayLabel, style: t.rowMeta.copyWith(color: c.textSecondary)),
                ],
              ),
            ],
          ),
        ),
        chartLabel(l10n.sportsHourlyLabel),
        SizedBox(
          height: 120,
          child: Semantics(
            label: l10n.sportsHourlyLabel,
            child: _HourBars(hours: traffic.hours, now: DateTime.now().hour, labels: true),
          ),
        ),
        if (traffic.days.isNotEmpty) ...[
          chartLabel(l10n.sportsDailyLabel),
          SizedBox(
            height: 130,
            child: Semantics(
              label: l10n.sportsDailyLabel,
              child: CustomPaint(
                painter: _BarsPainter(
                  values: [for (final (_, n) in traffic.days) n.inNum],
                  highlight: -1,
                  fill: tint.surface,
                  strong: tint.text,
                  labels: {
                    for (final (i, (day, _)) in traffic.days.indexed)
                      i: weekday.format(day),
                  },
                  labelStyle: t.cellMeta.copyWith(color: c.textTertiary),
                  valueStyle: t.cellMeta.copyWith(color: c.textSecondary),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: Gap.m),
      ],
    );
  }
}
