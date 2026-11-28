import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/portal.dart';
import '../../systems/portal/schedule.dart';
import '../async_view.dart';

/// 「今天」页的日程磁贴：接下来那件事最大，今天剩下的排在它下面。
///
/// 数据来自门户的日程中心，课、校历与用户自己加的日程已经由服务端并在一处——这
/// 正是「今天」页要的形状：今天要做什么，不分它来自哪个系统。
///
/// 与「课表」页取的不是同一个来源，这是有意的。课表页要的是整学期的结构，日程页
/// 要的是这一天实际发生什么，而**调课只在日程里看得见**：学校把某个周日定成「上
/// 星期二的课」时，教务那边的周次位图不变，门户校历里会多出一条。
///
/// 课的颜色借课表的：同一门课在两个页面上是同一个颜色，一眼就对得上。只读本机缓存
/// 的课表，不为配色多打一次研究生系统；没缓存过就用中性色。
class ScheduleCard extends ConsumerWidget {
  const ScheduleCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(todayScheduleProvider);
    final courses = ref.watch(scheduleCoursesProvider).value ?? const {};
    if (day.showsValue) return _day(context, day.requireValue, courses);
    return _shell(
      context,
      RucAsync(
        value: day,
        onRetry: () => ref.invalidate(todayScheduleProvider),
        data: (_) => const SizedBox.shrink(),
      ),
    );
  }

  Widget _shell(BuildContext context, Widget child) => Container(
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: child,
      );

  /// 下一件事单独一块，其余的排在它下面的白底里。
  ///
  /// **下一节课整块用这门课的颜色，不在白卡片左边挂色条。**后者是用户明确否掉的
  /// 那种一眼像模板的画法；整块底色与课表页的课程块是同一种语言。
  Widget _day(BuildContext context, ScheduleDay day,
      Map<String, ({String course, int tint})> courses) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final now = DateTime.now();

    final allDay = [for (final e in day.events) if (e.allDay) e];
    final timed = [
      for (final e in day.events)
        if (!e.allDay && e.to.isAfter(now)) e,
    ]..sort((a, b) => a.from.compareTo(b.from));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (allDay.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.s),
            child: Text(
              allDay.map((e) => e.title).join(' · '),
              style: t.label.copyWith(color: c.brand),
            ),
          ),
        if (timed.isEmpty)
          _shell(
            context,
            Padding(
              padding: const EdgeInsets.all(Gap.xl + 2),
              child: Text(l10n.scheduleNothingLeft, style: t.heading),
            ),
          )
        else ...[
          _Next(event: timed.first, course: courses[timed.first.title]),
          if (timed.length > 1) ...[
            const SizedBox(height: Gap.m - 2),
            _shell(
              context,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Gap.s),
                child: Column(
                  children: [
                    for (final event in timed.skip(1))
                      _Later(event: event, course: courses[event.title]),
                  ],
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

/// 节次写在日程的备注里：「课程:网络与通信01;上课时间：星期1 第7～9节;老师:…」。
String? _periods(ScheduleEvent event) {
  final match = RegExp(r'第(\d+)～(\d+)节').firstMatch(event.note);
  return match == null ? null : '第 ${match[1]}–${match[2]} 节';
}

class _Next extends StatelessWidget {
  const _Next({required this.event, required this.course});

  final ScheduleEvent event;
  final ({String course, int tint})? course;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    // 课表里对得上的课用它的颜色；对不上的（自己加的日程、没开过课表页）用白底。
    final tint = course == null ? null : c.courses[course!.tint % c.courses.length];
    final bg = tint?.surface ?? c.surface;
    final fg = tint?.text ?? c.textPrimary;
    final soft = tint == null ? c.textSecondary : tint.text.withValues(alpha: 0.78);
    final meta = [
      if (event.location.isNotEmpty) event.location,
      ?_periods(event),
    ].join(' · ');

    return Container(
      padding: const EdgeInsets.all(Gap.xl + 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(course?.course ?? event.title,
                    style: t.heading.copyWith(color: fg)),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: Gap.xs),
                  Text(meta, style: t.body.copyWith(color: soft)),
                ],
              ],
            ),
          ),
          const SizedBox(width: Gap.m),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(DateFormat.Hm().format(event.from),
                  style: t.figureL.copyWith(color: fg)),
              const SizedBox(height: Gap.s),
              Text(DateFormat.Hm().format(event.to),
                  style: t.figureS.copyWith(color: soft)),
            ],
          ),
        ],
      ),
    );
  }
}

/// 下一件之后的那些，一行一件。
class _Later extends StatelessWidget {
  const _Later({required this.event, required this.course});

  final ScheduleEvent event;
  final ({String course, int tint})? course;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xl + 2, Gap.s, Gap.xl + 2, Gap.s),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(DateFormat.Hm().format(event.from),
                style: t.figureS),
          ),
          Container(
            width: 10,
            height: 10,
            margin: const EdgeInsets.only(right: Gap.m),
            decoration: BoxDecoration(
              color: course == null
                  ? c.textTertiary
                  : c.courses[course!.tint % c.courses.length].surface,
              shape: BoxShape.circle,
            ),
          ),
          Expanded(
            child: Text(
              [course?.course ?? event.title, event.location]
                  .where((s) => s.isNotEmpty)
                  .join(' · '),
              style: t.rowTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
