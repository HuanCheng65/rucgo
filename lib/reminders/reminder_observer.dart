/// 「App 取到数据时」的那个时机：看着几个 provider，取到新数据就交给排程器。
///
/// 用 [ProviderObserver] 旁观，而不是自己去 watch 那几个 provider：自己 watch 会让它们
/// 在没登录时也去取、让本该随页面丢掉的预约清单一直留着。旁观只在别处已经取到时才
/// 动，取数的时机与次数和没有提醒时一模一样。
///
/// 数据来源：
/// - 上课：「今天」页日程磁贴的 [scheduleOutlookProvider]（今天到本周日，本周没有课
///   了连同下周）。没放日程磁贴就取不到，上课提醒也就不排。
/// - 预约：[myReservationsProvider]，「今天」页的预约磁贴与「我的预约」页。
/// - 活动：[joinedActivitiesProvider]，只在活动页取，「今天」页上没有。
/// - 图书到期：[libraryLoansProvider]，图书馆页、今天页，以及定时取数（只对用过图书馆的人）。
/// - 考试：[examsProvider]，考试安排页，以及前台的定时取数（见 `background/refresh.dart`）。
/// - 自己添加的日程、待办截止：[storedAgendaProvider]，读本机存着的，改了就重排。
/// - 余额、电量：[cardAccountProvider]、[dormPowerProvider]。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/library/library.dart';
import '../state/library.dart';
import '../agenda/repeat.dart' show addDays, dateOf;
import '../state/academic.dart';
import '../state/activities.dart';
import '../state/agenda.dart';
import '../state/booking.dart';
import '../state/portal.dart';
import '../state/reminders.dart';
import '../state/sample_scope.dart';
import '../state/smartcard.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/undergraduate/exams.dart';
import 'reminder_scheduler.dart';
import '../state/plugged.dart';

final class ReminderObserver extends ProviderObserver {
  const ReminderObserver(this.scheduler, {required this.classesChanged, this.track});

  final ReminderScheduler scheduler;

  /// 日程取到了：相对课表的自动任务按新课表重排（见 `background/refresh.dart`）。
  final Future<void> Function(ProviderContainer container) classesChanged;

  /// 后台取数时收下每一件排程的活，等它们做完再结束，出错也由那边接。前台为 null：
  /// 活照常在微任务里做，出错交给区域的未捕获错误。
  final void Function(Future<void>)? track;

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) =>
      _seen(context, value);

  @override
  void didUpdateProvider(ProviderObserverContext context, Object? previousValue, Object? newValue) =>
      _seen(context, newValue);

  void _seen(ProviderObserverContext context, Object? value) {
    if (value is! AsyncData) return;
    final provider = context.provider;
    final container = context.container;
    // 不在通知回调里同步地读别的 provider、改存储：此刻容器正在更新这一个。挪到
    // 下一个微任务。排程出错不在这里接：交给区域的未捕获错误，与别处的异步错误一样
    // 报出来。
    void later(Future<void> Function() job) {
      final done = Future.microtask(() async {
        if (container.read(sampleDataProvider)) return;
        container.read(reminderPluginsProvider);
        await job();
      });
      if (track case final track?) {
        track(done);
      } else {
        unawaited(done);
      }
    }

    if (provider == scheduleOutlookProvider) {
      final outlook = value.value as ScheduleOutlook;
      later(() async {
        // 日程里课的标题是班级名，课程名来自本机缓存的课表，不联网。
        final courses = await container.readSettled(scheduleCoursesProvider.future);
        await scheduler.syncClasses(outlook.days, {
          for (final MapEntry(:key, :value) in courses.entries) key: value.course,
        });
      });
      later(() => classesChanged(container));
    } else if (provider == myReservationsProvider) {
      later(() => scheduler.syncReservations(value.value as List<Reservation>));
    } else if (provider == joinedActivitiesProvider) {
      later(() => scheduler.syncActivities(value.value as List<JoinedActivity>));
    } else if (provider == examsProvider) {
      final batches = value.value as List<(ExamBatch, List<Exam>)>;
      later(() => scheduler.syncExams([for (final (_, exams) in batches) ...exams]));
    } else if (provider == libraryLoansProvider) {
      later(() => scheduler.syncLoans((value.value as LibraryLoans).loans));
    } else if (provider == storedAgendaProvider) {
      final agenda = value.value as StoredAgenda;
      final today = dateOf(DateTime.now());
      later(() => scheduler.syncEvents(agenda.events(today, addDays(today, 30))));
      later(() => scheduler.syncTodos(agenda.todos));
    } else if (provider == cardAccountProvider) {
      final account = value.value as CardAccount;
      later(() => scheduler.checkBalance(
          account.balance, container.read(reminderThresholdsProvider).balance));
    } else if (provider == dormPowerProvider) {
      // 没绑宿舍时没有电量，无从判断。
      final kwh = (value.value as DormPower).power?.kwh;
      if (kwh == null) return;
      later(() =>
          scheduler.checkPower(kwh, container.read(reminderThresholdsProvider).power));
    }
  }
}
