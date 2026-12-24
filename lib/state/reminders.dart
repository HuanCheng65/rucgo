/// 提醒页的状态：各类开关与提前量、系统通知权限。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/reminder_services.dart';
import '../reminders/reminder_plan.dart';
import '../reminders/reminder_scheduler.dart';
import '../reminders/reminder_thresholds.dart';
import '../systems/portal/identity.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'obe.dart' show obeAccountProvider;
import 'plugins.dart' show pluginKernelProvider, serviceRevisionProvider;
import 'tasks.dart' show isTaskNoticeId;
import 'today_tiles.dart';

/// 提醒页上显示的设置。存储与重排都在排程器里，这里只是给界面一份可 watch 的。
class ReminderChoices {
  const ReminderChoices({required this.on, required this.lead, required this.quietInClass, required this.tasksOn});

  final Map<ReminderKind, bool> on;

  /// 只有按时刻的几类有。
  final Map<ReminderKind, Duration> lead;

  /// 上课期间不通知，对全部通知生效。
  final bool quietInClass;

  /// 自动任务的通知。
  final bool tasksOn;

  /// [shown] 里开着的有几项（连同自动任务），设置首页的「已开启 N 项」。
  int count(List<ReminderKind> shown) => shown.where((k) => on[k]!).length + (tasksOn ? 1 : 0);

  ReminderChoices _with({Map<ReminderKind, bool>? on, Map<ReminderKind, Duration>? lead, bool? quietInClass, bool? tasksOn}) =>
      ReminderChoices(
        on: on ?? this.on,
        lead: lead ?? this.lead,
        quietInClass: quietInClass ?? this.quietInClass,
        tasksOn: tasksOn ?? this.tasksOn,
      );
}

/// 提醒页上有哪几类。新成绩只在后台取，后台只取得到研究生的成绩，本科生没有这一项。
/// 身份还没读出来时也先不列它。新作业、新课件来自 OBE，没登录 OBE 的不列。Remi 主动发来的要有
/// 插件放进来才列。
final shownReminderKindsProvider = Provider<List<ReminderKind>>((ref) {
  final graduate = ref.watch(accountProvider).value?.current.level == StudyLevel.graduate;
  final obe = ref.watch(obeAccountProvider).value != null;
  ref.watch(serviceRevisionProvider(reminderKinds));
  final kinds = ref.read(pluginKernelProvider).get(reminderKinds, null);
  return [
    for (final kind in ReminderKind.values)
      if (switch (kind) {
        ReminderKind.grades => graduate,
        ReminderKind.homework || ReminderKind.courseware => obe,
        ReminderKind.remi => kinds.contains(kind),
        ReminderKind.usage || ReminderKind.hospital => false,
        _ => true,
      })
        kind,
  ];
}, name: 'shownReminderKinds');

/// 把插件接到排程器上：发哪几类、发之前改一遍。插件变了就重排。排程之前读一次。
final reminderPluginsProvider = Provider<ReminderPlugins>((ref) {
  final kernel = ref.watch(pluginKernelProvider);
  final scheduler = ref.read(reminderSchedulerProvider);
  final plugins = KernelReminders(kernel);
  (int, int) now() => (kernel.revision(reminderKinds), kernel.revision(reminderList));
  var seen = now();
  void changed() {
    if (now() == seen) return;
    seen = now();
    unawaited(Future.microtask(scheduler.pluginsChanged));
  }

  scheduler.plugins = plugins;
  kernel.addChangeListener(changed);
  ref.onDispose(() {
    kernel.removeChangeListener(changed);
    if (identical(scheduler.plugins, plugins)) scheduler.plugins = null;
  });
  return plugins;
}, name: 'reminderPlugins');

class ReminderChoicesNotifier extends Notifier<ReminderChoices> {
  ReminderScheduler get _scheduler => ref.read(reminderSchedulerProvider);

  @override
  ReminderChoices build() {
    final settings = ref.watch(reminderSchedulerProvider).settings;
    return ReminderChoices(
      on: {for (final kind in ReminderKind.values) kind: settings.isOn(kind)},
      lead: {
        for (final kind in ReminderKind.values)
          if (kind.timed) kind: settings.lead(kind),
      },
      quietInClass: settings.quietInClass,
      tasksOn: settings.tasksOn,
    );
  }

  Future<void> setOn(ReminderKind kind, bool on) async {
    await _scheduler.setOn(kind, on);
    state = state._with(on: {...state.on, kind: on});
  }

  Future<void> setLead(ReminderKind kind, Duration lead) async {
    await _scheduler.setLead(kind, lead);
    state = state._with(lead: {...state.lead, kind: lead});
  }

  /// 提醒按新设置重排；自动任务的由页面接着重排（要用到整个容器）。
  Future<void> setQuietInClass(bool on) async {
    await _scheduler.setQuietInClass(on);
    state = state._with(quietInClass: on);
  }

  /// 关掉时撤掉已经排给系统的自动任务通知；打开时由页面接着重排相对课表的那些。
  Future<void> setTasksOn(bool on) async {
    await _scheduler.settings.setTasksOn(on);
    if (!on) {
      final port = _scheduler.port;
      for (final id in await port.pendingIds()) {
        if (isTaskNoticeId(id)) await port.cancel(id);
      }
    }
    state = state._with(tasksOn: on);
  }
}

final reminderChoicesProvider = NotifierProvider<ReminderChoicesNotifier, ReminderChoices>(
  ReminderChoicesNotifier.new,
  name: 'reminderChoices',
);

/// 系统允不允许发通知。每次进提醒页、回到前台时现查：人可能刚去系统设置里改过。
final notificationsAllowedProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(reminderSchedulerProvider).port.enabled(),
  name: 'notificationsAllowed',
);

/// 余额、电量提醒此刻用的阈值，跟着「今天」页磁贴的设置走。null 是磁贴上关了提醒。
final reminderThresholdsProvider = Provider<({int? balance, double? power})>((ref) {
  final slots = ref.watch(todayTilesProvider);
  final configs = ref.watch(tileConfigProvider);
  return (balance: balanceThreshold(slots, configs), power: powerThreshold(slots, configs));
}, name: 'reminderThresholds');
