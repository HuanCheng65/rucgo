import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/schedule.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';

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
class ScheduleCard extends StatefulWidget {
  const ScheduleCard({super.key, required this.app});

  final AppContext app;

  @override
  State<ScheduleCard> createState() => _ScheduleCardState();
}

class _ScheduleCardState extends State<ScheduleCard> {
  Loadable<ScheduleDay> _state = const Loading();

  /// 班级名（如「网络与通信01」）→ 课程名与色板序号。
  Map<String, ({String course, int tint})> _courses = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _state = const Loading());

    final next = await loadInto(() async {
      final today = DateTime.now();
      final days = await widget.app.portal.schedule(from: today, to: today);
      if (days.isEmpty) {
        // 问的那天必然在返回里，哪怕它没有事。一天都没有说明接口的形状变了，
        // 交出一份空日程会显示成「今天没有安排」，把故障说成了闲适。
        throw StateError('日程接口没有返回今天，问的是 $today');
      }
      return days.first;
    });
    final courses = await _cachedCourses();

    if (mounted) {
      setState(() {
        _state = next;
        _courses = courses;
      });
    }
  }

  /// 从本机缓存的课表里取「班级名 → 课程名、颜色」。
  ///
  /// 没开过课表页就没有缓存，返回空表。缓存读坏了（内容解析不了、文件读不了）也当
  /// 作没有：颜色只是锦上添花，不该因为它让日程本身显示不出来；同一份缓存坏了，
  /// 课表页打开时会照常把错误报出来，不会被这里藏住。
  Future<Map<String, ({String course, int tint})>> _cachedCourses() async {
    try {
      final graduate = widget.app.graduate;
      final term = (await graduate.cachedTerms())?.value.firstOrNull;
      if (term == null) return const {};
      final cached = await graduate.cachedTimetable(term);
      if (cached == null) return const {};
      final shown = cached.value;
      return {
        for (final task in shown.timetable.courses)
          task.className: (
            course: task.courseName,
            tint: shown.tints.of(task.classCode),
          ),
      };
    } on FormatException {
      return const {};
    } on FileSystemException {
      return const {};
    }
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return switch (_state) {
      Loading() => _shell(context, RucMessage.loading()),
      NeedsLogin(system: final system) => _shell(
          context, RucNeedsLogin(system: system, onSignIn: () => _signIn(system))),
      Failed(error: final error) =>
        _shell(context, RucFailure(error: error, onRetry: _load)),
      Ready(value: final day) => _day(context, day),
    };
  }

  Widget _shell(BuildContext context, Widget child) => Container(
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: child,
      );

  Widget _day(BuildContext context, ScheduleDay day) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final now = DateTime.now();

    final allDay = [for (final e in day.events) if (e.allDay) e];
    final timed = [
      for (final e in day.events)
        if (!e.allDay && e.to.isAfter(now)) e,
    ]..sort((a, b) => a.from.compareTo(b.from));

    return _shell(
      context,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (allDay.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.xl + 2, Gap.l, Gap.xl, 0),
              child: Text(
                allDay.map((e) => e.title).join(' · '),
                style: t.cardTitle.copyWith(fontSize: 14, color: c.brand),
              ),
            ),
          if (timed.isEmpty)
            Padding(
              padding: const EdgeInsets.all(Gap.xl + 2),
              child: Text(l10n.scheduleNothingLeft,
                  style: t.cardTitle.copyWith(fontSize: 18)),
            )
          else ...[
            _Next(event: timed.first, course: _courses[timed.first.title]),
            for (final event in timed.skip(1))
              _Later(event: event, course: _courses[event.title]),
            if (timed.length > 1) const SizedBox(height: Gap.s),
          ],
        ],
      ),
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
    final bar = course == null ? c.textPrimary : c.courses[course!.tint].surface;
    final meta = [
      if (event.location.isNotEmpty) event.location,
      ?_periods(event),
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xl + 2, Gap.xl, Gap.xl + 2, Gap.xl),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 6,
              decoration: BoxDecoration(
                  color: bar, borderRadius: BorderRadius.circular(3)),
            ),
            const SizedBox(width: Gap.l),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(course?.course ?? event.title,
                      style: t.pageTitle.copyWith(fontSize: 24, height: 1.25)),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: Gap.xs),
                    Text(meta,
                        style: t.body.copyWith(
                            fontWeight: FontWeight.w500,
                            color: c.textSecondary)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: Gap.m),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(DateFormat.Hm().format(event.from),
                    style: t.figureL.copyWith(fontSize: 30)),
                Text(DateFormat.Hm().format(event.to),
                    style: t.figureM
                        .copyWith(fontSize: 14, color: c.textSecondary)),
              ],
            ),
          ],
        ),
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
                style: t.figureM.copyWith(fontSize: 15)),
          ),
          Container(
            width: 4,
            height: 18,
            margin: const EdgeInsets.only(right: Gap.m),
            decoration: BoxDecoration(
              color: course == null
                  ? c.textTertiary
                  : c.courses[course!.tint].surface,
              borderRadius: BorderRadius.circular(2),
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
