import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/term_calendar.dart';
import '../../state/today_tiles.dart';
import 'tiles/tile_specs.dart';

/// 日期下面固定的一行「一览」。
///
/// 平时写星期与学期进度（「星期六 · 第 12 周」，考试周、放假时写「考试周」「寒假」）。
/// 有紧急的事、而页面上没放对应的磁贴时，这一行换成那件事，点了去对应的页面；
/// 不止一件时左右划着看。
///
/// **高度永远是一行**：有事没事都不挪动下面的网格——位置是人自己排的，挤下去就是
/// 打断。放了磁贴的不在这里重复：磁贴自己会变成「紧急」的样子。
class TodayGlance extends ConsumerWidget {
  const TodayGlance({super.key, required this.nav});

  final TodayNav nav;

  static const height = 24.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final placed = {for (final slot in ref.watch(todayTilesProvider)) ...slot.members};
    final events = [
      for (final spec in tileSpecs)
        if (!placed.contains(spec.id))
          if (spec.glance?.call(ref, l10n) case final text?) (spec, text),
    ];
    return SizedBox(
      height: height,
      child: events.isEmpty
          ? _Calm(ref: ref)
          : PageView(
              children: [
                for (final (i, (spec, text)) in events.indexed)
                  _Event(
                    text: text,
                    position: events.length > 1 ? '${i + 1}/${events.length}' : null,
                    onTap: () => spec.open(context, nav),
                  ),
              ],
            ),
    );
  }
}

/// 平时那一行：星期，加上学期进度。
class _Calm extends StatelessWidget {
  const _Calm({required this.ref});

  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final now = DateTime.now();
    final weekday = DateFormat.EEEE(Localizations.localeOf(context).toString()).format(now);
    final calendar = ref.watch(termCalendarProvider);
    final String text;
    VoidCallback? onTap;
    switch (calendar) {
      case AsyncValue(value: final term?):
        final during = term.during(now);
        final week = term.weekOf(now);
        text = during != null
            ? l10n.glanceDuring(weekday, during.name)
            : week != null
                ? l10n.glanceWeek(weekday, week)
                : weekday;
      case AsyncValue(hasError: true, isLoading: false):
        // 校历没取到：星期照写，后面说一声，点一下重取。
        text = '$weekday · ${l10n.tileFailed}';
        onTap = () => ref.invalidate(termCalendarProvider);
      default:
        text = weekday;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
      ),
    );
  }
}

/// 有事时那一行：打头一块深色写「什么时候」，后面写是什么。
class _Event extends StatelessWidget {
  const _Event({required this.text, required this.position, required this.onTap});

  /// 「8 分钟后 · 并行计算 · 公教二 2101」，第一段是什么时候。
  final String text;

  /// 「1/2」，只有一件时没有。
  final String? position;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final cut = text.indexOf(' · ');
    final when = cut < 0 ? null : text.substring(0, cut);
    final what = cut < 0 ? text : text.substring(cut + 3);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Row(
        children: [
          if (when != null) ...[
            DecoratedBox(
              decoration: ShapeDecoration(color: c.textPrimary, shape: rucShape(Radii.mark)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                child: Text(when, style: t.badge.copyWith(color: c.surface)),
              ),
            ),
            const SizedBox(width: Gap.s),
          ],
          // 箭头紧跟在字后面，不推到行尾：行尾在头像底下，离字太远就不像一回事。
          Flexible(
            child: Text(what,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.label.copyWith(color: c.textPrimary, fontWeight: FontWeight.w600)),
          ),
          Text([' ', ?position, '›'].join(' '), style: t.label),
        ],
      ),
    );
  }
}
