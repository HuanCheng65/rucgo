import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart' show SessionExpired;
import '../../state/term_calendar.dart';

/// 日期下面那一行：星期，加上学期进度（「星期一 · 第 13 周」，考试周、放假时写
/// 「考试周」「寒假」）。永远只写这些；要做的事在下面的「此刻」里，见 `today_now.dart`。
class TodayGlance extends ConsumerWidget {
  const TodayGlance({super.key});

  static const height = 24.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
      // 没登录不是加载失败：下面的磁贴各自会给登录，这里只写星期。
      case AsyncValue(error: SessionExpired(), isLoading: false):
        text = weekday;
      case AsyncValue(hasError: true, isLoading: false):
        // 校历没取到：星期照写，后面说一声，点一下重取。
        text = '$weekday · ${l10n.tileFailed}';
        onTap = () => ref.invalidate(termCalendarProvider);
      default:
        text = weekday;
    }
    return RucPressScale(
      scale: 0.97,
      enabled: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          height: height,
          child: Align(
            alignment: Alignment.centerLeft,
            // 校历取到以后补上第几周：交替淡入淡出。
            child: RucSwitcher(
              alignment: Alignment.centerLeft,
              child: Text(text, key: ValueKey(text), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
            ),
          ),
        ),
      ),
    );
  }
}
