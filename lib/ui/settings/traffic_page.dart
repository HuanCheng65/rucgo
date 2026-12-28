import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../agent/model_usage.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/traffic.dart';
import '../../state/model_usage.dart' show appModelUsage;
import '../assistant/usage_page.dart' show tokenCount;
import 'settings_widgets.dart';
import 'storage_page.dart' show formatBytes;

/// 一天的流量：系统记的各段，加上 App 自己记的用途。
class TrafficDay {
  TrafficDay(this.date);

  final DateTime date;
  final spans = <TrafficSpan>[];
  var uses = const <TrafficUse, TrafficUsed>{};

  /// 模型用量里记着的请求，记用途以前的日子也有。
  final requests = <UsageRecord>[];

  /// 用途从这一天以前就开始记了，系统的总数减去记下的才是网页、邮件这些没单独记的。
  var whole = false;

  TrafficUsed get rest {
    int left(int total, Iterable<int> used) => max(0, used.fold(total, (sum, n) => sum - n));
    return (
      sent: left(spans.fold(0, (n, s) => n + s.sent), uses.values.map((u) => u.sent)),
      received: left(spans.fold(0, (n, s) => n + s.received), uses.values.map((u) => u.received)),
    );
  }

  int sum([bool Function(TrafficSpan)? test]) =>
      spans.where(test ?? (_) => true).fold(0, (total, span) => total + span.bytes);
}

/// 有流量的各天，新的在前。
List<TrafficDay> trafficDays(
  List<TrafficSpan> spans,
  Map<String, Map<TrafficUse, TrafficUsed>> uses, [
  List<UsageRecord> requests = const [],
]) {
  final days = <DateTime, TrafficDay>{};
  TrafficDay day(DateTime at) {
    final date = DateUtils.dateOnly(at);
    return days.putIfAbsent(date, () => TrafficDay(date));
  }

  for (final span in spans) {
    day(span.from).spans.add(span);
  }
  for (final MapEntry(:key, :value) in uses.entries) {
    if (DateTime.tryParse(key) case final date?) day(date).uses = value;
  }
  for (final request in requests) {
    day(request.at).requests.add(request);
  }
  final first = uses.keys.fold<String?>(null, (a, b) => a == null || b.compareTo(a) < 0 ? b : a);
  if (first != null) {
    for (final day in days.values) {
      day.whole = day.date.isAfter(DateTime.parse(first));
    }
  }
  return days.values.toList()..sort((a, b) => b.date.compareTo(a.date));
}

/// 调试用：App 每天用了多少流量。点一天看是什么时候、用在哪。
class TrafficPage extends StatefulWidget {
  const TrafficPage({super.key, this.system = const SystemTraffic(), this.log, this.usage});

  final SystemTraffic system;
  final TrafficLog? log;
  final ModelUsageLog? usage;

  @override
  State<TrafficPage> createState() => _TrafficPageState();
}

class _TrafficPageState extends State<TrafficPage> {
  late final _days = _load();

  Future<List<TrafficDay>> _load() async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day - 45);
    final usage = widget.usage ?? appModelUsage;
    return trafficDays(await widget.system.since(from), await (widget.log ?? trafficLog).read(), [
      for (var month = DateTime(from.year, from.month); !month.isAfter(now); month = DateTime(month.year, month.month + 1))
        for (final r in await usage.month(month))
          if (!r.at.isBefore(from)) r,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: FutureBuilder(
        future: _days,
        builder: (context, snapshot) => RucPage(
          title: l10n.debugTrafficTitle,
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            if (snapshot.error case final error?)
              SettingsGroup(first: true, children: [SettingsTile(title: l10n.debugTrafficFailed, subtitle: '$error')]),
            RucSwitcher(
              child: switch (snapshot.data) {
                null => const SizedBox.shrink(),
                final days => SettingsGroup(
                    first: true,
                    children: [
                      if (days.isEmpty) SettingsTile(title: l10n.debugTrafficNone),
                      for (final day in days)
                        SettingsTile(
                          title: _date(day.date),
                          subtitle: l10n.debugTrafficMobileOf(formatBytes(day.sum((s) => !s.wifi))),
                          value: formatBytes(day.sum()),
                          onTap: () => Navigator.of(context)
                              .push(MaterialPageRoute<void>(builder: (_) => TrafficDayPage(day: day))),
                        ),
                    ],
                  ),
              },
            ),
          ],
        ),
      ),
    );
  }
}

String _date(DateTime date) => DateFormat('MM-dd').format(date);

class TrafficDayPage extends StatelessWidget {
  const TrafficDayPage({super.key, required this.day});

  final TrafficDay day;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final time = DateFormat('HH:mm');

    // 点不了的行不显示 value。
    Widget size(int bytes) => Text(formatBytes(bytes), style: context.type.rowMeta);
    String where(bool wifi, bool? foreground) => [
          wifi ? l10n.debugTrafficWifi : l10n.debugTrafficMobile,
          if (foreground case final foreground?) foreground ? l10n.debugTrafficForeground : l10n.debugTrafficBackground,
        ].join(' ');
    String way(int sent, int received) => l10n.debugTrafficWay(formatBytes(sent), formatBytes(received));

    Widget total(String title, Iterable<TrafficSpan> spans) {
      final sent = spans.fold(0, (sum, s) => sum + s.sent), received = spans.fold(0, (sum, s) => sum + s.received);
      return SettingsTile(title: title, subtitle: way(sent, received), trailing: size(sent + received));
    }

    final kinds = {for (final s in day.spans) (s.wifi, s.foreground)};
    final spans = [...day.spans]..sort((a, b) => a.from.compareTo(b.from));
    final uses = day.uses.entries.toList()
      ..sort((a, b) => (b.value.sent + b.value.received).compareTo(a.value.sent + a.value.received));
    return Scaffold(
      body: RucPage(
        title: _date(day.date),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          if (kinds.isNotEmpty)
            SettingsGroup(
              first: true,
              children: [
                for (final (wifi, foreground) in kinds)
                  total(where(wifi, foreground), day.spans.where((s) => s.wifi == wifi && s.foreground == foreground)),
              ],
            ),
          if (uses.isNotEmpty || day.whole)
            SettingsGroup(
              first: kinds.isEmpty,
              label: l10n.debugTrafficUses,
              footer: day.whole ? null : l10n.debugTrafficUsesFooter,
              children: [
                for (final MapEntry(key: use, :value) in uses)
                  SettingsTile(
                    title: switch (use) {
                      TrafficUse.model => l10n.debugTrafficModel,
                      TrafficUse.picture => l10n.debugTrafficPicture,
                      TrafficUse.school => l10n.debugTrafficSchool,
                      TrafficUse.web => l10n.debugTrafficWeb,
                      TrafficUse.download => l10n.debugTrafficDownload,
                    },
                    subtitle: way(value.sent, value.received),
                    trailing: size(value.sent + value.received),
                  ),
                if (day.whole)
                  SettingsTile(
                    title: l10n.debugTrafficRest,
                    subtitle: way(day.rest.sent, day.rest.received),
                    trailing: size(day.rest.sent + day.rest.received),
                  ),
              ],
            ),
          if (day.requests.isNotEmpty)
            SettingsGroup(
              label: l10n.debugTrafficRequests,
              children: [
                // 与系统的时段一样两小时一段，好对照。
                for (var hour = 0; hour < 24; hour += 2)
                  if ([for (final r in day.requests) if (r.at.hour ~/ 2 * 2 == hour) r] case final some when some.isNotEmpty)
                    SettingsTile(
                      title: '${'$hour'.padLeft(2, '0')}:00–${'${(hour + 2) % 24}'.padLeft(2, '0')}:00',
                      subtitle: l10n.debugTrafficTokens(
                        tokenCount(l10n, some.fold(0, (n, r) => n + r.input + r.cached)),
                        tokenCount(l10n, some.fold(0, (n, r) => n + r.output)),
                      ),
                      trailing: Text(l10n.debugTrafficTimesOf(some.length), style: context.type.rowMeta),
                    ),
              ],
            ),
          if (spans.isNotEmpty)
            SettingsGroup(
              label: l10n.debugTrafficTimes,
              children: [
                for (final s in spans)
                  SettingsTile(
                    title: '${time.format(s.from)}–${time.format(s.to)}',
                    subtitle: where(s.wifi, s.foreground),
                    trailing: size(s.bytes),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
