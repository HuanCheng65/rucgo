import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/components.dart';
import '../design/motion_kit.dart';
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
    backgroundColor: context.colors.surface,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.reminderPromptTitle, style: sheet.type.heading),
            const SizedBox(height: Gap.s),
            Text(l10n.reminderPromptBody,
                style: sheet.type.body.copyWith(color: sheet.colors.textSecondary)),
            const SizedBox(height: Gap.xl),
            RucButton(
              label: l10n.reminderAllowNotifications,
              primary: true,
              onPressed: () => Navigator.of(sheet).pop(true),
            ),
            const SizedBox(height: Gap.s),
            RucButton(
              label: l10n.reminderPromptLater,
              muted: true,
              onPressed: () => Navigator.of(sheet).pop(false),
            ),
          ],
        ),
      ),
    ),
  );
  await scheduler.settings.setPermissionAsked();
  if (allow == true) await scheduler.port.request();
  ref.invalidate(notificationsAllowedProvider);
}
