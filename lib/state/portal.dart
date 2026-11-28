import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import '../systems/graduate/timetable_source.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/portal/schedule.dart';
import '../systems/portal/service_app.dart';
import 'dependencies.dart';
import 'identity.dart';

/// 门户的数据：日程、通知、服务清单。
PortalRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(portalRepositoryProvider);
}

/// 今天的日程。
final todayScheduleProvider = FutureProvider<ScheduleDay>((ref) async {
  final today = DateTime.now();
  final days = await _repo(ref).schedule(from: today, to: today);
  if (days.isEmpty) {
    // 问的那天必然在返回里，哪怕它没有事。一天都没有说明接口的形状变了，
    // 交出一份空日程会显示成「今天没有安排」，把故障说成了闲适。
    throw StateError('日程接口没有返回今天，问的是 $today');
  }
  return days.first;
}, name: 'todaySchedule');

/// 日程里课的颜色：班级名（如「网络与通信01」）→ 课程名与色板序号。
///
/// 只读本机缓存的课表，不为配色多打一次研究生系统；没开过课表页就是空表。缓存读
/// 坏了（内容解析不了、文件读不了）也当作没有：颜色只是锦上添花，不该因为它让日程
/// 本身显示不出来；同一份缓存坏了，课表页打开时会照常把错误报出来，不会被这里藏住。
final scheduleCoursesProvider =
    FutureProvider<Map<String, ({String course, int tint})>>((ref) async {
  // 课表按身份来自研究生系统或本科教务，配色跟着同一个来源。
  final level = (await ref.watch(accountProvider.future)).current.level;
  final TimetableSource source = level == StudyLevel.undergraduate
      ? ref.watch(undergraduateRepositoryProvider)
      : ref.watch(graduateRepositoryProvider);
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

/// 「今天」页通知卡片上的那几条。
final noticePreviewProvider = FutureProvider<NoticePage>(
  (ref) => _repo(ref).notices(rows: 5),
  name: 'noticePreview',
);

/// 通知列表每页几条。
const noticePageSize = 20;

/// 通知列表的一页（从 1 起）。键是页码与筛选条件。
final noticePageProvider =
    FutureProvider.autoDispose.family<NoticePage, (int, NoticeQuery)>(
  (ref, key) => _repo(ref)
      .notices(page: key.$1, rows: noticePageSize, query: key.$2),
  name: 'noticePage',
);

final noticeFiltersProvider = FutureProvider<NoticeFilters>(
  (ref) => _repo(ref).noticeFilters(),
  name: 'noticeFilters',
);

/// 一条通知的详情。取的同时就在门户里标成已读了，所以取到之后让列表重取，未读
/// 标记跟着消掉。
final noticeDetailProvider = FutureProvider.autoDispose.family<NoticeDetail, int>(
  (ref, id) async {
    final detail = await _repo(ref).noticeDetail(id);
    invalidateNoticeLists(ref.invalidate);
    return detail;
  },
  name: 'noticeDetail',
);

/// 让「今天」页的通知卡片与通知列表重取。标过已读之后用。
void invalidateNoticeLists(void Function(ProviderOrFamily) invalidate) {
  invalidate(noticePreviewProvider);
  invalidate(noticePageProvider);
}

final serviceAppsProvider = FutureProvider<List<ServiceApp>>(
  (ref) => _repo(ref).serviceApps(),
  name: 'serviceApps',
);
