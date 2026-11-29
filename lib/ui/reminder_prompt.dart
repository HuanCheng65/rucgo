import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/components.dart';
import '../design/sheet.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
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
  final allow = await showRucSheet<bool>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: l10n.reminderPromptTitle,
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Gap.s,
        children: [
          RucButton(
            label: l10n.reminderAllowNotifications,
            primary: true,
            onPressed: () => Navigator.of(sheet).pop(true),
          ),
          RucButton(
            label: l10n.reminderPromptLater,
            muted: true,
            onPressed: () => Navigator.of(sheet).pop(false),
          ),
        ],
      ),
      children: [
        // 与标题左缘对齐：内容区比标题少缩进 Gap.s。
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.s),
          child: Text(l10n.reminderPromptBody, style: sheet.type.body),
        ),
      ],
    ),
  );
  await scheduler.settings.setPermissionAsked();
  if (allow == true) await scheduler.port.request();
  ref.invalidate(notificationsAllowedProvider);
}
