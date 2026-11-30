import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/components.dart';
import '../design/sheet.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
import '../reminders/reminder_plan.dart' show ReminderKind, reminderLeadText;
import '../state/dependencies.dart';
import '../state/reminders.dart';

/// 登录后第一次取到日程时问一次通知权限。提醒默认开着，不问就一条也发不出来。
///
/// 只问这一次：点「暂不开启」、或在系统框里拒绝，都记成问过，之后不再弹；提醒页
/// 上显示通知未开启与去系统设置的入口。系统里已经允许了就不弹，直接记成问过。
Future<void> askNotificationsOnce(BuildContext context, WidgetRef ref) async {
  final scheduler = ref.read(reminderSchedulerProvider);
  scheduler.permissionPromptDue.value = false;
  if (scheduler.settings.permissionAsked) return;
  if (await scheduler.port.enabled()) {
    await scheduler.settings.setPermissionAsked();
    return;
  }
  if (!context.mounted) return;
  final l10n = L10n.of(context);
  // 拿接下来的那节课举例；上课提醒关着、或者近几天没课，就说一句总的。
  final next = scheduler.nextClass;
  final body = next != null && scheduler.settings.isOn(ReminderKind.classes)
      ? l10n.reminderPromptClassBody(
          _when(l10n, next.at, DateTime.now()),
          next.course,
          reminderLeadText(l10n, scheduler.settings.lead(ReminderKind.classes)),
        )
      : l10n.reminderPromptBody;
  final allow = await showRucSheet<bool>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: l10n.reminderPromptTitle,
      // 不开启放在标题行的文字动作；下拉、点外面或返回也一样，都算问过了。
      trailing: (label: l10n.reminderPromptLater, onTap: () => Navigator.of(sheet).pop(false)),
      action: RucButton(
        label: l10n.reminderAllowNotifications,
        primary: true,
        onPressed: () => Navigator.of(sheet).pop(true),
      ),
      children: [
        // 与标题左缘对齐：内容区比标题少缩进 Gap.s。
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.s),
          child: Text(body, style: sheet.type.body),
        ),
      ],
    ),
  );
  await scheduler.settings.setPermissionAsked();
  if (allow == true) await scheduler.port.request();
  ref.invalidate(notificationsAllowedProvider);
}

/// 那节课的时刻：今天只写「10:00」，明天写「明天 10:00」，再往后写星期。
String _when(L10n l10n, DateTime at, DateTime now) {
  final time = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  final days = DateTime(at.year, at.month, at.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  if (days == 0) return time;
  if (days == 1) return l10n.reminderPromptTomorrow(time);
  final weekday = [
    l10n.weekdayMon,
    l10n.weekdayTue,
    l10n.weekdayWed,
    l10n.weekdayThu,
    l10n.weekdayFri,
    l10n.weekdaySat,
    l10n.weekdaySun,
  ][at.weekday - 1];
  return l10n.reminderPromptOnDay(weekday, time);
}
