import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../calendar/calendar_plan.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/calendar_sync.dart';
import '../../state/dependencies.dart';
import '../../plugins/calendar_services.dart' show calendarPluginPrefix;
import '../async_view.dart';
import 'plugin_settings.dart';
import 'settings_widgets.dart';

/// 日历同步：总开关、同步哪几类、上次同步的结果。
///
/// 打开总开关时问日历权限；没给就不打开，顶上一段说明附入口——问过了去系统设置，
/// 这一次就是在这里问的。同步在背后自己跑，失败了在「上次同步」那一行写原因，
/// 不弹窗。
class CalendarSyncPage extends ConsumerStatefulWidget {
  const CalendarSyncPage({super.key});

  @override
  ConsumerState<CalendarSyncPage> createState() => _CalendarSyncPageState();
}

class _CalendarSyncPageState extends ConsumerState<CalendarSyncPage> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // 去系统设置里开了权限再回来，顶上那一段要自己消失。
    _lifecycle = AppLifecycleListener(
        onResume: () => ref.read(calendarSyncProvider.notifier).recheckAccess());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final sync = ref.watch(calendarSyncProvider);
    final notifier = ref.read(calendarSyncProvider.notifier);

    return Scaffold(
      body: RucPage(
        title: l10n.calendarSettingsTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucExpand(open: sync.accessDenied, builder: (_) => const _AccessOffBanner()),
          SettingsGroup(
            first: true,
            footer: l10n.calendarSyncFooter,
            children: [
              SettingsSwitchTile(
                title: l10n.calendarSyncSwitch,
                value: sync.on,
                onChanged: notifier.setOn,
              ),
            ],
          ),
          RucExpand(
            open: sync.on,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsGroup(
                  label: l10n.calendarScopesLabel,
                  footer: l10n.calendarScopesFooter,
                  children: [
                    for (final (scope, title) in [
                      (CalendarScope.courses, l10n.calendarScopeCourses),
                      (CalendarScope.exams, l10n.calendarScopeExams),
                      (CalendarScope.personal, l10n.calendarScopePersonal),
                    ])
                      providedByApp(context, ref, '$calendarPluginPrefix${scope.name}', title) ?? SettingsSwitchTile(
                        title: title,
                        value: sync.scopes.contains(scope),
                        onChanged: (on) => notifier.setScope(scope, on),
                      ),
                  ],
                ),
                SettingsGroup(
                  footer: _skippedText(l10n, sync.skipped),
                  children: [_StatusTile(sync: sync, onRetry: () => notifier.syncAll(force: true))],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 读不懂的那几条，一条一行写在「上次同步」下面。
  static String? _skippedText(L10n l10n, List<CalendarSkipped> skipped) {
    if (skipped.isEmpty) return null;
    final date = DateFormat.MMMd(l10n.localeName);
    return [
      for (final s in skipped)
        switch (s) {
          SkippedMakeup(:final day, :final title) => l10n.calendarSkippedMakeup(date.format(day), title),
          SkippedExam(:final course, :final time) => l10n.calendarSkippedExam(course, time),
        },
    ].join('\n');
  }
}

/// 「上次同步」：时刻、正在同步，或者失败的原因加一个重试；要登录的是登录。
class _StatusTile extends ConsumerWidget {
  const _StatusTile({required this.sync, required this.onRetry});

  final CalendarSyncState sync;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final failure = sync.failure;
    final value = sync.syncing
        ? l10n.calendarSyncing
        : switch (sync.lastSync) {
            null => l10n.calendarNeverSynced,
            final at => _when(l10n, at),
          };
    return SettingsTile(
      title: l10n.calendarLastSync,
      subtitle: switch (failure) {
        null => null,
        _ when isOffline(failure) => l10n.calendarFailedOffline,
        SessionExpired() => l10n.calendarFailedSignIn,
        _ => l10n.calendarFailed,
      },
      trailing: RucSwitcher(
        fast: true,
        alignment: Alignment.centerRight,
        child: failure != null && !sync.syncing
            ? switch (failure) {
                // 要登录的，重试没有用。登录好了同步自己会再跑一遍。
                SessionExpired(:final system) => RucTextButton(
                    key: const ValueKey('login'),
                    label: l10n.actionLogin,
                    onPressed: () => unawaited(signIn(context, ref, system)),
                  ),
                _ => RucTextButton(key: const ValueKey('retry'), label: l10n.actionRetry, onPressed: onRetry),
              }
            : Text(value, key: ValueKey(value), style: context.type.rowMeta.copyWith(color: c.textSecondary)),
      ),
    );
  }

  static String _when(L10n l10n, DateTime at) {
    final now = DateTime.now();
    final time = DateFormat.Hm(l10n.localeName).format(at);
    if (at.year == now.year && at.month == now.month && at.day == now.day) {
      return l10n.calendarSyncedToday(time);
    }
    return l10n.calendarSyncedOn(DateFormat.MMMd(l10n.localeName).format(at), time);
  }
}

/// 没有日历权限时顶上那一段。样子与提醒页的「通知未开启」相同。
class _AccessOffBanner extends ConsumerWidget {
  const _AccessOffBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final port = ref.read(calendarEngineProvider).port;
    return SettingsBanner(
      icon: Icons.event_busy_rounded,
      title: l10n.calendarPermissionOffTitle,
      body: l10n.calendarPermissionOffBody,
      // 走到这里时系统的授权框已经弹过（打开开关那一下），安卓不会再弹，
      // 只能去系统设置里开。
      actionLabel: l10n.reminderOpenSystemSettings,
      onAction: port.openSettings,
    );
  }
}
