/// 排程：App 取到数据时，把这一类的旧提醒撤掉、按新数据重排；余额、电量越过阈值
/// 时发一次。
///
/// 前台取到数据时做，后台每两小时取一次时也做（数据从哪来见 `reminder_observer.dart`
/// 与 `background/refresh.dart`）。预约在网页上取消了，已排的提醒要等下次取到预约
/// 时才撤。
library;

import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../systems/library/library.dart';
import '../agenda/agenda.dart';
import '../l10n/l10n.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/portal/schedule.dart';
import '../systems/repair/repair.dart';
import '../systems/undergraduate/exams.dart';
import 'notification_port.dart';
import 'reminder_plan.dart';
import 'reminder_settings.dart';

/// 提醒里归插件管的（lib/plugins/reminder_services.dart）。
abstract interface class ReminderPlugins {
  /// App 还发不发这一类；被应用整类代替了就不发。
  bool sends(ReminderKind kind);

  /// 发之前让插件改一遍。
  Future<List<Reminder>> revise(ReminderKind kind, List<Reminder> items);
}

class ReminderScheduler {
  ReminderScheduler({
    required this.port,
    required this.settings,
    required this.locale,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final NotificationPort port;
  final ReminderSettings settings;

  /// 通知用哪种语言写：设置里选的语言，跟随系统时为 null。
  final Locale? Function() locale;

  final DateTime Function() _clock;

  /// 排程器在界面之外，内核随界面重建：每次用之前由那边放上新的。没有就照原样发。
  ReminderPlugins? plugins;

  bool _on(ReminderKind kind) => settings.isOn(kind) && (plugins?.sends(kind) ?? true);

  Future<List<Reminder>> _revise(ReminderKind kind, List<Reminder> items) async =>
      await plugins?.revise(kind, items) ?? items;

  /// 插件变了：按时刻的全部重排。
  Future<void> pluginsChanged() => _replanTimed();

  /// 各类最近一次取到的数据。改了开关或提前量，按它重排，不必等下次取数。
  final _latest = <ReminderKind, List<Reminder> Function(L10n, Duration, DateTime)>{};

  /// 各类的排程依次进行：两次取数挨得很近时，前一次的「撤旧、排新」做完才轮到后
  /// 一次，不会交错成两份都在或都不在。
  final _queues = <ReminderKind, Future<void>>{};

  /// 上一次已成功排进系统的计划签名（按类）：重复取到同样数据时跳过全量撤旧重排，
  /// 避免每次冷启动与后台刷新反复改写几十条系统精确闹钟。
  final _plannedSignature = <ReminderKind, String>{};

  /// 登录后第一次取到日程、还没问过通知权限时为 true，由外壳弹一张面板来问。
  final permissionPromptDue = ValueNotifier<bool>(false);

  /// 最近取到的日程里接下来的第一节课。问通知权限的面板拿它举例。
  ({DateTime at, String course})? nextClass;

  /// 最近取到的日程里的课，「上课期间不通知」按它推迟。还没取到时不推迟。
  List<ClassSpan> _classes = const [];

  /// 开着「上课期间不通知」时，落在课上的推到那节课下课。
  Reminder _quiet(Reminder r, DateTime at) {
    final end = settings.quietInClass ? classEndAt(_classes, at) : null;
    return end == null ? r.movedTo(at) : r.movedTo(end);
  }

  /// 现在就该发的：此刻在上课（且开着「上课期间不通知」）就排到下课，否则立即弹出。
  Future<void> _deliver(Reminder reminder, L10n l10n) async {
    for (final r in await _revise(reminder.kind, [reminder])) {
      final now = _clock();
      final end = settings.quietInClass ? classEndAt(_classes, now) : null;
      if (end != null) {
        await port.schedule(r.movedTo(end), l10n);
      } else if (r.at.isAfter(now.add(const Duration(minutes: 1)))) {
        // 插件改到了以后再发。
        await port.schedule(r, l10n);
      } else {
        await port.show(r, l10n);
      }
    }
  }

  /// 通知用的语言，自动任务的通知也用它。
  L10n get l10n => _l10n;

  L10n get _l10n => notificationL10n(locale());

  Future<T> _serial<T>(ReminderKind kind, Future<T> Function() job) {
    final next = (_queues[kind] ?? Future.value()).then((_) => job());
    // 队列里只留「做完了」：一次失败不该让这一类之后的排程全都跟着失败。失败本身
    // 由返回的 next 交给调用方。
    _queues[kind] = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// 关着就撤掉这一类排好的；开着就按最近的数据重排。
  ///
  /// 开着、但这次启动以来还没取到这一类的数据（改提前量时活动页还没打开过）：已排的
  /// 留着不动，下次取到时再按新的提前量重排。撤掉而排不上新的，等于把提醒丢了。
  static String _signature(List<Reminder> items) => [
        for (final r in items) '${r.id}|${r.at.millisecondsSinceEpoch}|${r.title}|${r.body}',
      ].join('\n');

  Future<void> _replan(ReminderKind kind) => _serial(kind, () async {
        final plan = _latest[kind];
        final on = _on(kind);
        if (on && plan == null) return;
        final pending = await port.pendingIds();
        final owned = [for (final id in pending) if (kind.owns(id)) id];
        if (!on) {
          for (final id in owned) {
            await port.cancel(id);
          }
          _plannedSignature.remove(kind);
          return;
        }
        final l10n = _l10n;
        final now = _clock();
        final wanted = await _revise(kind, plan!(l10n, settings.lead(kind), now));
        final planned = [
          for (final r in wanted)
            if (r.at.isAfter(now)) _quiet(r, r.at),
        ];
        final sig = _signature(planned);
        final plannedIds = {for (final r in planned) r.id};
        if (_plannedSignature[kind] == sig &&
            owned.length == plannedIds.length &&
            owned.every(plannedIds.contains)) {
          return;
        }
        for (final id in owned) {
          await port.cancel(id);
        }
        for (final r in planned) {
          await port.schedule(r, l10n);
        }
        _plannedSignature[kind] = sig;
      });

  Future<void> syncClasses(List<ScheduleDay> days, Map<String, String> courseNames) {
    _latest[ReminderKind.classes] = (l10n, lead, now) =>
        planClasses(l10n: l10n, days: days, courseNames: courseNames, lead: lead, now: now);
    _classes = classSpans(days);
    final now = _clock();
    nextClass = days
        .expand((d) => d.events)
        .where((e) => e.categoryId == scheduleClassCategory && !e.allDay && e.from.isAfter(now))
        .map((e) => (at: e.from, course: courseNames[e.title] ?? e.title))
        .fold<({DateTime at, String course})?>(null, (a, b) => a == null || b.at.isBefore(a.at) ? b : a);
    if (!settings.permissionAsked && ReminderKind.values.any(_on)) {
      permissionPromptDue.value = true;
    }
    // 课变了，别的几类推到哪节下课也跟着变：按时刻的全部重排。
    return _replanTimed();
  }

  Future<void> _replanTimed() async {
    for (final kind in ReminderKind.values) {
      if (kind.timed) await _replan(kind);
    }
  }

  /// 改了「上课期间不通知」：按时刻的提醒全部按新设置重排。自动任务的由调用方重排。
  Future<void> setQuietInClass(bool on) async {
    await settings.setQuietInClass(on);
    await _replanTimed();
  }

  Future<void> syncReservations(List<Reservation> records) {
    _latest[ReminderKind.reservations] = (l10n, lead, now) =>
        planReservations(l10n: l10n, records: records, lead: lead, now: now);
    return _replan(ReminderKind.reservations);
  }

  Future<void> syncActivities(List<JoinedActivity> joined) {
    _latest[ReminderKind.activities] = (l10n, lead, now) =>
        planActivities(l10n: l10n, joined: joined, lead: lead, now: now);
    return _replan(ReminderKind.activities);
  }

  /// 取到考试安排时，[exams] 是各批次摊平的全部考试。
  ///
  /// 考试时间读不出的那几场（见 [examStart]）不排提醒，在这里
  /// 记一条日志，好对着原文补上格式。
  Future<void> syncExams(List<Exam> exams) {
    for (final e in exams) {
      if (examStart(e) == null) debugPrint('考试「${e.course}」的时间读不出，不排提醒：${e.time}');
    }
    _latest[ReminderKind.exams] = (l10n, lead, now) =>
        planExams(l10n: l10n, exams: exams, lead: lead, now: now);
    return _replan(ReminderKind.exams);
  }

  /// 自己添加的日程，往后一个月的。
  Future<void> syncEvents(List<AgendaEvent> events) {
    _latest[ReminderKind.events] =
        (l10n, lead, now) => planEvents(l10n: l10n, events: events, lead: lead, now: now);
    return _replan(ReminderKind.events);
  }

  /// 存在本机的待办，做完的也可以在里面。
  Future<void> syncTodos(List<AgendaTodo> todos) {
    _latest[ReminderKind.todos] =
        (l10n, lead, now) => planTodos(l10n: l10n, todos: todos, lead: lead, now: now);
    return _replan(ReminderKind.todos);
  }

  /// 取到在借的书时。
  Future<void> syncLoans(List<LibraryLoan> loans) {
    _latest[ReminderKind.library] =
        (l10n, lead, now) => planLoans(l10n: l10n, loans: loans, lead: lead, now: now);
    return _replan(ReminderKind.library);
  }

  /// 取到余额时。[below] 为 null 是磁贴上关了提醒。
  Future<void> checkBalance(int cents, int? below) =>
      _threshold(ReminderKind.balance, cents, below,
          (l10n, now) => balanceReminder(l10n, cents: cents, below: below!, now: now));

  /// 取到宿舍电量时。[below] 为 null 是磁贴上关了提醒。
  Future<void> checkPower(double kwh, double? below) =>
      _threshold(ReminderKind.power, kwh, below,
          (l10n, now) => powerReminder(l10n, kwh: kwh, below: below!, now: now));

  Future<void> _threshold(ReminderKind kind, num value, num? below,
          Reminder Function(L10n, DateTime) reminder) =>
      _serial(kind, () async {
        final step = thresholdStep(
          enabled: _on(kind),
          alerted: settings.alerted(kind),
          value: value,
          threshold: below,
        );
        // 只有真发出去了才记成已提醒：没有通知权限时发不出去，等有了权限、下次
        // 取到时还低，照样该提醒。
        if (step.notify && await port.enabled()) {
          final l10n = _l10n;
          await _deliver(reminder(l10n, _clock()), l10n);
          await settings.setAlerted(kind, true);
        } else if (step.alerted != settings.alerted(kind)) {
          await settings.setAlerted(kind, step.alerted);
        }
      });

  /// 后台取到了新出的成绩。[courses] 是这几门课的课程名。
  ///
  /// 返回这几门算不算交代过了：发了，或者开关关着（不要这项提醒）是 true；没有通知
  /// 权限发不出去是 false，等有了权限还该提醒。
  Future<bool> notifyGrades(List<String> courses) =>
      _serial(ReminderKind.grades, () async {
        if (courses.isEmpty) throw ArgumentError('没有新成绩，不该来发通知');
        if (!_on(ReminderKind.grades)) return true;
        if (!await port.enabled()) return false;
        final l10n = _l10n;
        await _deliver(gradesReminder(l10n, courses: courses, now: _clock()), l10n);
        return true;
      });

  /// 后台取到了有结果的申请。返回值同 [notifyGrades]。
  Future<bool> notifyApplications(List<({String name, String status})> results) =>
      _serial(ReminderKind.applications, () async {
        if (results.isEmpty) throw ArgumentError('没有有结果的申请，不该来发通知');
        if (!_on(ReminderKind.applications)) return true;
        if (!await port.enabled()) return false;
        final l10n = _l10n;
        await _deliver(applicationsReminder(l10n, results: results, now: _clock()), l10n);
        return true;
      });

  /// 报修有了结果：发一条，规矩同 [notifyApplications]。
  Future<bool> notifyRepairs(List<RepairTicket> tickets) => _serial(ReminderKind.applications, () async {
        if (tickets.isEmpty) throw ArgumentError('没有有结果的报修，不该来发通知');
        if (!_on(ReminderKind.applications)) return true;
        if (!await port.enabled()) return false;
        final l10n = _l10n;
        await _deliver(repairsReminder(l10n, tickets: tickets, now: _clock()), l10n);
        return true;
      });

  /// 后台取到了新作业（[moved] 是截止时间改了的）。返回值同 [notifyGrades]。
  Future<bool> notifyHomework(List<HomeworkNotice> works, {required bool moved}) => _notify(
      ReminderKind.homework, works, (l10n, now) => homeworkReminder(l10n, works: works, moved: moved, now: now));

  /// 后台取到了新课件。返回值同 [notifyGrades]。
  Future<bool> notifyCourseware(List<({String course, String name})> files) =>
      _notify(ReminderKind.courseware, files, (l10n, now) => coursewareReminder(l10n, files: files, now: now));

  /// 模型这个月花的到了用户定的数。返回值同 [notifyGrades]。
  Future<bool> notifyUsage({required int cap, required double automatic}) => _notify(
      ReminderKind.usage, [cap], (l10n, now) => usageReminder(l10n, cap: cap, automatic: automatic, now: now));

  Future<bool> _notify(ReminderKind kind, List<Object?> news, Reminder Function(L10n l10n, DateTime now) reminder) =>
      _serial(kind, () async {
        if (news.isEmpty || !_on(kind)) return true;
        if (!await port.enabled()) return false;
        final l10n = _l10n;
        await _deliver(reminder(l10n, _clock()), l10n);
        return true;
      });

  /// 校医院放号时提醒看 [departments]，排在 [at]；空的就撤掉排好的。没有通知权限时排不了，返回 false。
  Future<bool> remindHospital(List<String> departments, DateTime at) => _serial(ReminderKind.hospital, () async {
        await port.cancel(ReminderKind.hospital.idBase);
        if (departments.isEmpty) return true;
        if (!await port.enabled()) return false;
        final l10n = _l10n;
        await port.schedule(hospitalReminder(l10n, departments: departments, at: at), l10n);
        return true;
      });

  /// Remi 主动说了一段。[at] 在以后的排到那时，否则现在就发。[slot] 是当天第几条：不同的不互相盖掉。
  Future<void> notifyRemi({required String title, required String body, required int slot, DateTime? at}) =>
      _serial(ReminderKind.remi, () async {
        if (!settings.isOn(ReminderKind.remi) || !await port.enabled()) return;
        final l10n = _l10n;
        final now = _clock();
        final later = at != null && at.isAfter(now);
        final reminder = Reminder(
          id: ReminderKind.remi.idBase + slot,
          kind: ReminderKind.remi,
          at: later ? at : now,
          title: title,
          body: body,
          target: const OpenRemi(),
        );
        later ? await port.schedule(_quiet(reminder, at), l10n) : await _deliver(reminder, l10n);
      });

  /// 后台取数撞上登录失效（[secondFactor] 为 true 是要二次身份验证）：发一条，当天
  /// 不再发。已排好的上课、预约提醒不动。
  Future<void> noticeSignIn({required bool secondFactor}) async {
    final now = _clock();
    final day = '${now.year}-${now.month}-${now.day}';
    if (settings.signInNoticed == day || !await port.enabled()) return;
    final l10n = _l10n;
    await port.showSignInNotice(
      secondFactor ? l10n.reminderVerifyTitle : l10n.reminderSignInTitle,
      secondFactor ? l10n.reminderVerifyBody : l10n.reminderSignInBody,
      l10n,
    );
    await settings.setSignInNoticed(day);
  }

  /// 提醒页改了开关或提前量。
  Future<void> setOn(ReminderKind kind, bool on) async {
    await settings.setOn(kind, on);
    if (kind.timed) return _replan(kind);
    // 立即发的几类在课上时排到了下课：关掉时那些也撤掉。
    if (!on) {
      for (final id in await port.pendingIds()) {
        if (kind.owns(id)) await port.cancel(id);
      }
    }
  }

  /// 又能取到数据了（重新登录、验证过了）：下次再失效当天也照样提醒。
  Future<void> signedIn() => settings.clearSignInNoticed();

  Future<void> setLead(ReminderKind kind, Duration lead) async {
    await settings.setLead(kind, lead);
    await _replan(kind);
  }

  /// 换身份、退出：上一个人的课、预约、活动的提醒全部撤掉，阈值记录清掉。
  Future<void> forgetIdentity() async {
    _latest.clear();
    _plannedSignature.clear();
    await Future.wait(_queues.values);
    await port.cancelAll();
    await settings.forgetIdentity();
  }
}

/// 通知用的语言。[locale] 是用户在设置里选的，跟随系统为 null。
L10n notificationL10n(Locale? locale) {
  final wanted = locale ?? PlatformDispatcher.instance.locale;
  final supported = L10n.supportedLocales
      .where((l) => l.languageCode == wanted.languageCode)
      .firstOrNull;
  // 系统语言不在支持之列时用模板语言（中文），与界面的取法一致。
  return lookupL10n(supported ?? L10n.supportedLocales.first);
}
