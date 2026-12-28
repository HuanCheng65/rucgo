import 'dart:developer' show log;
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../calendar/schedule_fill.dart';
import '../systems/graduate/timetable.dart';
import '../plugins/data_services.dart';
import '../plugins/kernel.dart' show Service;
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/portal/schedule.dart';
import '../systems/portal/service_app.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'plugged.dart';
import 'plugins.dart' show serviceRevisionProvider;
import 'snapshots.dart';
import 'sources.dart';

/// 门户的数据：日程、通知、服务清单。
PortalRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(portalRepositoryProvider);
}

/// 「今天」页日程磁贴要显示的：今天剩下的，或者往后最近有安排的那一天。
class ScheduleOutlook {
  const ScheduleOutlook({
    required this.allDay,
    required this.remaining,
    this.ahead,
    this.nextWeek = false,
    this.days = const [],
  });

  /// 今天的整天事项（校历上的节日、调课说明）。
  final List<ScheduleEvent> allDay;

  /// 今天还没结束的、有时刻的事，早的在前。
  final List<ScheduleEvent> remaining;

  /// 今天剩下的没有了时，往后最近有安排的那一天；两周内都没有就是空。
  final ScheduleDay? ahead;

  /// [ahead] 在下周，不在本周。
  final bool nextWeek;

  /// 这一次取到的每一天：今天到下周日。上课提醒按它排。
  final List<ScheduleDay> days;
}

/// 日程磁贴的数据，也是上课提醒的来源。
///
/// 按周取，本周（今天到周日）与下周各取一次：今天剩下的没有了，就看往后最近有安排
/// 的那一天。**不把区间一次拉长**：实测区间拉到半年时服务端只回校历、课整类消失
/// （见 [PortalRepository.calendarNotes]），按周取则两类都在。
///
/// 下周总是一起取，即使本周还有课：上课提醒按 [ScheduleOutlook.days] 整批重排，
/// 前台与后台取的必须是同一段日子，否则前台一打开就把后台排到下周的提醒撤掉。后台
/// 0–6 点不跑，周日晚上那次也要把周一早上的课排上。
///
/// 取回来的那段日子落盘（见 `snapshots.dart`），「今天剩下的」每次按此刻现算。
final scheduleOutlookProvider = FutureProvider<ScheduleOutlook>((ref) async {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final sunday = today.add(Duration(days: DateTime.daysPerWeek - today.weekday));
  final monday = sunday.add(const Duration(days: 1));
  final fetched = await ref.source(Sources.schedule, () async {
    final repo = _repo(ref);
    // 一前一后地取，不并发：并发的 `.wait` 出错时抛的是包了一层的 ParallelWaitError，
    // 会话失效就认不出来了，界面上不会给出登录入口。
    final week = await repo.schedule(from: today, to: sunday);
    final next = await repo.schedule(from: monday, to: monday.add(const Duration(days: 6)));
    return [...week, ...next];
  }, snapshot: scheduleCodec(today), plugs: _plugs);
  final days = await _filled(ref, fetched);
  final week = [for (final d in days) if (!d.day.isAfter(sunday)) d];
  final next = [for (final d in days) if (d.day.isAfter(sunday)) d];

  final todayDay = week.where((d) => d.day == today).firstOrNull;
  if (todayDay == null) {
    // 问的那天必然在返回里，哪怕它没有事。没有说明接口的形状变了，交出一份空
    // 日程会显示成「今天没有安排」，把故障说成了闲适。
    throw StateError('日程接口没有返回今天，问的是 $today 到 $sunday');
  }
  List<ScheduleEvent> timed(ScheduleDay d) => [for (final e in d.events) if (!e.allDay) e];
  final allDay = [for (final e in todayDay.events) if (e.allDay) e];
  final remaining = [for (final e in timed(todayDay)) if (e.to.isAfter(now)) e];
  if (remaining.isNotEmpty) {
    return ScheduleOutlook(allDay: allDay, remaining: remaining, days: days);
  }

  ScheduleDay? firstAfter(List<ScheduleDay> days, DateTime after) =>
      (days.where((d) => d.day.isAfter(after) && timed(d).isNotEmpty).toList()
            ..sort((a, b) => a.day.compareTo(b.day)))
          .firstOrNull;

  final later = firstAfter(week, today);
  if (later != null) {
    return ScheduleOutlook(allDay: allDay, remaining: const [], ahead: later, days: days);
  }
  return ScheduleOutlook(
    allDay: allDay,
    remaining: const [],
    ahead: firstAfter(next, sunday),
    nextWeek: true,
    days: days,
  );
}, name: Sources.schedule.name);

/// 这一周（周一到周日）每天的日程，给「本周课表」磁贴。
///
/// 同样按周取：一周的区间里课与校历都在。用的是门户日程而不是课表缓存——调课只在
/// 日程里看得见，而且本科生、研究生都有。
final weekScheduleProvider = FutureProvider<List<ScheduleDay>>((ref) {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  return ref.source(Sources.weekSchedule, () async {
    final days = await _repo(ref).schedule(from: monday, to: monday.add(const Duration(days: 6)));
    if (days.length != DateTime.daysPerWeek) {
      // 问一周，每天都该在返回里，哪怕那天没事。少了说明接口的形状变了。
      throw StateError('问 $monday 起的一周，日程接口回了 ${days.length} 天');
    }
    return days..sort((a, b) => a.day.compareTo(b.day));
  }, snapshot: scheduleCodec(monday), plugs: _plugs).then((days) => _filled(ref, days));
}, name: Sources.weekSchedule.name);

/// [monday] 起那一周（周一到周日）的日程，日程页滚到哪一周取哪一周。本周与「本周课表」磁贴是同一份，
/// 别的周取过就留在内存里。
final scheduleWeekProvider = FutureProvider.autoDispose.family<List<ScheduleDay>, DateTime>((ref, monday) async {
  final now = DateTime.now();
  if (monday == DateTime(now.year, now.month, now.day - (now.weekday - 1))) {
    return ref.watch(weekScheduleProvider.future);
  }
  final days = await ref.source(Sources.scheduleWeek, () async {
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    return await _repo(ref).schedule(from: monday, to: sunday);
  }, argument: monday, plugs: _plugs);
  return _filled(ref, days);
}, name: Sources.scheduleWeek.name);

/// 本机存着的本学期课表与校历，不为此联网。没开过课表页是 null。课表页取到新的以后作废。
final storedTermProvider = FutureProvider<({Timetable timetable, CalendarNotes? notes})?>((ref) async {
  final timetable = (await _storedTimetables(ref))?.now;
  return timetable == null ? null : (timetable: timetable, notes: await _storedNotes(ref, timetable));
}, name: 'storedTerm');

/// 任意一段（两端都含）的日程，每次现取。Remi 与迷你应用从这里取，和「今天」页一样
/// 补上门户漏掉的课：两边各取各的，就会一边有课、一边说没课。
///
/// 按周分开取：区间长了服务端会把课整类漏掉，见 [scheduleOutlookProvider]。
final scheduleRangeProvider =
    FutureProvider.autoDispose.family<List<ScheduleDay>, ({DateTime from, DateTime to})>((ref, range) async {
  final repo = _repo(ref);
  final to = DateTime(range.to.year, range.to.month, range.to.day);
  final days = <ScheduleDay>[];
  for (var from = DateTime(range.from.year, range.from.month, range.from.day);
      !from.isAfter(to);
      from = DateTime(from.year, from.month, from.day + 7)) {
    final end = DateTime(from.year, from.month, from.day + 6);
    days.addAll(await repo.schedule(from: from, to: end.isAfter(to) ? to : end));
  }
  return _filled(ref, days);
}, name: 'scheduleRange');

/// 日程会跟着变的两个服务。
const _plugs = <Service>[scheduleData, timetableData];

/// 门户日程交出去之前：插件改了课表就跟着改，补上门户漏掉的课（见 [fillFromTimetable]），
/// 再给改日程的插件过一遍。「课」只有这一个出口。
Future<List<ScheduleDay>> _filled(Ref ref, List<ScheduleDay> days) async {
  if (days.isEmpty) return days;
  final stored = await _storedTimetables(ref);
  var filled = days;
  if (stored case (:final school, :final now) when now.firstMonday != null) {
    final notes = await _storedNotes(ref, now);
    filled = fillFromTimetable(
      followTimetable(days, school: school, now: now, termNotes: notes),
      now,
      termNotes: notes,
    );
  }
  final sorted = [for (final d in days) d.day]..sort();
  return ref.plugged(scheduleData, (from: sorted.first, to: sorted.last), Future.value(filled));
}

/// 本机存着的整学期校历。没存过、读坏了、推不出第一周都是 null。
Future<CalendarNotes?> _storedNotes(Ref ref, Timetable timetable) async {
  final monday = timetable.firstMonday;
  if (monday == null) return null;
  try {
    // 与课表页存的是同一段。
    return (await ref
            .read(portalRepositoryProvider)
            .cachedCalendarNotes(from: monday, to: timetable.lastSunday(monday)))
        ?.value;
  } on Object catch (error, stack) {
    log('读不出存着的校历，补课只看这几天的', name: 'schedule', error: error, stackTrace: stack);
    return null;
  }
}

/// 本机存着的本学期课表：学校的原样，和套过插件的。给日程补漏用（见 [fillFromTimetable]）。
///
/// 只读缓存，不为此联网；没开过课表页、缓存读坏了都当作没有——补课只是兜底。
Future<({Timetable school, Timetable now})?> _storedTimetables(Ref ref) async {
  ref.watch(serviceRevisionProvider(timetableData));
  try {
    final level = (await ref.watch(accountProvider.future)).current.level;
    final source = ref.read(timetablesProvider(level == StudyLevel.undergraduate));
    final terms = (await source.cachedTerms())?.value;
    if (terms == null || terms.isEmpty) return null;
    final term = source.defaultTerm(terms);
    final school = await source.school.cachedTimetable(term);
    if (school == null) return null;
    return (school: school.value.timetable, now: (await source.apply(term, Future.value(school.value))).timetable);
  } on Object catch (error, stack) {
    log('读不出存着的课表，日程这次不补课', name: 'schedule', error: error, stackTrace: stack);
    return null;
  }
}

/// 日程里课的颜色：班级名（如「网络与通信01」）→ 课程名与色板序号。
///
/// 只读本机缓存的课表，不为配色多打一次研究生系统；没开过课表页就是空表。缓存读
/// 坏了（内容解析不了、文件读不了）也当作没有：颜色只是锦上添花，不该因为它让日程
/// 本身显示不出来；同一份缓存坏了，课表页打开时会照常把错误报出来，不会被这里藏住。
final scheduleCoursesProvider =
    FutureProvider<Map<String, ({String course, int tint})>>((ref) async {
  // 课表按身份来自研究生系统或本科教务，配色跟着同一个来源。
  final level = (await ref.watch(accountProvider.future)).current.level;
  final source = ref.watch(timetablesProvider(level == StudyLevel.undergraduate));
  ref.watch(serviceRevisionProvider(timetableData));
  try {
    final terms = (await source.cachedTerms())?.value;
    if (terms == null || terms.isEmpty) return const {};
    final cached = await source.cachedTimetable(source.defaultTerm(terms));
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
}, name: 'scheduleCourses');

/// 在这里看过的通知（[Notice.id]）。门户那边已经标了已读，手上取过的列表照它把未读
/// 标记去掉，不必重取。
final readNoticesProvider = NotifierProvider<ReadNotices, Set<int>>(ReadNotices.new, name: 'readNotices');

class ReadNotices extends Notifier<Set<int>> {
  @override
  Set<int> build() {
    ref.watch(signInEpochProvider);
    return const {};
  }

  void add(int id) {
    if (!state.contains(id)) state = {...state, id};
  }
}

/// 「今天」页通知卡片上的那几条。
final noticePreviewProvider = FutureProvider<NoticePage>(
  (ref) async {
    final read = ref.watch(readNoticesProvider);
    final page = await ref.plugged(
      noticesData,
      (keyword: '', page: 1),
      ref.source(
        Sources.notices,
        () => _repo(ref).notices(rows: 5),
        plugs: const [noticesData],
        local: read.length,
      ),
    );
    return page.withRead(read);
  },
  name: Sources.notices.name,
);

/// 通知列表每页几条。
const noticePageSize = 20;

/// 通知列表的一页（从 1 起）。键是页码与筛选条件。取到以后又看过的，由页面照
/// [readNoticesProvider] 标成已读。
final noticePageProvider =
    FutureProvider.autoDispose.family<NoticePage, (int, NoticeQuery)>(
  (ref, key) => ref.plugged(
    noticesData,
    (keyword: key.$2.keyword, page: key.$1),
    ref.source(
      Sources.noticePage,
      () => _repo(ref).notices(page: key.$1, rows: noticePageSize, query: key.$2),
      argument: key,
      plugs: const [noticesData],
    ),
  ),
  name: Sources.noticePage.name,
);

/// 查通知：Remi 与应用用，一次要多少条由它们定。每问一次现取一次：没有页面看着它，答的又要是
/// 此刻的，不经 [SourceRef.source]。
final noticeSearchProvider = FutureProvider.autoDispose.family<NoticePage, ({int rows, NoticeQuery query})>(
  (ref, key) => ref.plugged(
    noticesData,
    (keyword: key.query.keyword, page: 1),
    _repo(ref).notices(rows: key.rows, query: key.query),
  ),
  name: 'noticeSearch',
);

final noticeFiltersProvider = FutureProvider<NoticeFilters>(
  (ref) => ref.source(Sources.noticeFilters, () => _repo(ref).noticeFilters()),
  name: Sources.noticeFilters.name,
);

/// 一条通知的详情。取的同时就在门户里标成已读了，取到之后记进 [readNoticesProvider]，
/// 列表上的未读标记跟着消掉。
final noticeDetailProvider = FutureProvider.autoDispose.family<NoticeDetail, int>(
  (ref, id) async {
    final detail = await ref.plugged(
      noticeDetailData,
      id,
      ref.source(
        Sources.noticeDetail,
        () => _repo(ref).noticeDetail(id),
        argument: id,
        plugs: const [noticeDetailData],
      ),
    );
    if (ref.mounted) ref.read(readNoticesProvider.notifier).add(id);
    return detail;
  },
  name: Sources.noticeDetail.name,
);

final serviceAppsProvider = FutureProvider<List<ServiceApp>>(
  (ref) => ref.source(Sources.serviceApps, () => _repo(ref).serviceApps()),
  name: Sources.serviceApps.name,
);
