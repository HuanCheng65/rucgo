import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/traffic.dart';
import 'settings_widgets.dart';
import 'storage_page.dart' show formatBytes;

/// 一天的流量：系统记的各段，加上 App 自己记的用途。
class TrafficDay {
  TrafficDay(this.date);

  final DateTime date;
  final spans = <TrafficSpan>[];
  var uses = const <TrafficUse, TrafficUsed>{};

  int sum([bool Function(TrafficSpan)? test]) =>
      spans.where(test ?? (_) => true).fold(0, (total, span) => total + span.bytes);
}

/// 有流量的各天，新的在前。
List<TrafficDay> trafficDays(List<TrafficSpan> spans, Map<String, Map<TrafficUse, TrafficUsed>> uses) {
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
  return days.values.toList()..sort((a, b) => b.date.compareTo(a.date));
}

/// 调试用：App 每天用了多少流量。点一天看是什么时候、用在哪。
class TrafficPage extends StatefulWidget {
  const TrafficPage({super.key, this.system = const SystemTraffic(), this.log});

  final SystemTraffic system;
  final TrafficLog? log;

  @override
  State<TrafficPage> createState() => _TrafficPageState();
}

class _TrafficPageState extends State<TrafficPage> {
  late final _days = _load();

  Future<List<TrafficDay>> _load() async {
    final now = DateTime.now();
    final spans = await widget.system.since(DateTime(now.year, now.month, now.day - 45));
    return trafficDays(spans, await (widget.log ?? trafficLog).read());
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
            if (snapshot.data case final days?)
              SettingsGroup(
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
          if (uses.isNotEmpty)
            SettingsGroup(
              first: kinds.isEmpty,
              label: l10n.debugTrafficUses,
              footer: l10n.debugTrafficUsesFooter,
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
