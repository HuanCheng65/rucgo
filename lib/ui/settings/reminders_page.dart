import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../background/refresh.dart' show planTaskNoticeBatch;
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../capabilities/permissions.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../miniapp/manage/manage_parts.dart' show pushManage;
import '../../miniapp/manage/permission_pages.dart';
import '../../miniapp/user_apps.dart';
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import '../mail/mail_labels.dart';
import '../../reminders/reminder_plan.dart';
import '../../reminders/reminder_settings.dart';
import '../../state/dependencies.dart';
import '../../plugins/reminder_services.dart' show reminderPluginPrefix;
import '../../state/reminders.dart';
import '../../state/today_tiles.dart';
import '../card/card_format.dart';
import '../today/tiles/tile_options.dart';
import 'plugin_settings.dart';
import 'settings_widgets.dart';

/// 通知：App 发的全部通知。最上面「上课期间不通知」对全部通知生效；下面按来源列出各类
/// 提醒的开关（按时刻的几类还有提前量）与自动任务的通知。
///
/// 余额、电量的阈值不在这里设：它们是磁贴自己的设置，这里只写出此刻用的是多少。
///
/// 通知权限在第一次打开任一开关时问；系统里没允许时顶上一段说明，附一个入口——
/// 问过了就去系统设置，没问过就在这里问。
class RemindersPage extends ConsumerWidget {
  const RemindersPage({super.key, this.focus});

  /// 从别处的入口进来时要指给用户看的那一类（如考试安排页的铃铛指「考试前」）：
  /// 进来时那一行底色闪一下。
  final ReminderKind? focus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final choices = ref.watch(reminderChoicesProvider);
    final notifier = ref.read(reminderChoicesProvider.notifier);
    final thresholds = ref.watch(reminderThresholdsProvider);
    final shown = ref.watch(shownReminderKindsProvider);
    final graduate = shown.contains(ReminderKind.grades);
    final obe = shown.contains(ReminderKind.homework);
    final remi = shown.contains(ReminderKind.remi);
    // 还在查时当作允许：查完没允许再显示那一段，免得一进来先闪一下。
    final allowed = ref.watch(notificationsAllowedProvider).value ?? true;

    final mailboxes = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final mailPrefs = ref.watch(mailPrefsProvider);

    Future<void> toggle(ReminderKind kind, bool on) async {
      final scheduler = ref.read(reminderSchedulerProvider);
      if (on && !scheduler.settings.permissionAsked) {
        await scheduler.settings.setPermissionAsked();
        if (!await scheduler.port.enabled()) await scheduler.port.request();
        ref.invalidate(notificationsAllowedProvider);
      }
      await notifier.setOn(kind, on);
    }

    // 自动任务的通知由任务自己排，开关或「上课期间不通知」变了，相对课表的那些按新
    // 设置重排。
    final container = ProviderScope.containerOf(context);

    Future<void> toggleTasks(bool on) async {
      final scheduler = ref.read(reminderSchedulerProvider);
      if (on && !scheduler.settings.permissionAsked) {
        await scheduler.settings.setPermissionAsked();
        if (!await scheduler.port.enabled()) await scheduler.port.request();
        ref.invalidate(notificationsAllowedProvider);
      }
      await notifier.setTasksOn(on);
      if (on) await planTaskNoticeBatch(container);
    }

    Future<void> toggleMail(MailAccount account, bool on) async {
      final schedule = ref.read(mailWatchSchedulerProvider);
      final scheduler = ref.read(reminderSchedulerProvider);
      ref.read(mailPrefsProvider.notifier).change((p) => p.copyWith(notify: {...p.notify, account.id: on}));
      await schedule(ref.read(mailPrefsProvider), mailboxes);
      if (on && !scheduler.settings.permissionAsked) {
        await scheduler.settings.setPermissionAsked();
        if (!await scheduler.port.enabled()) await scheduler.port.request();
        ref.invalidate(notificationsAllowedProvider);
      }
    }

    Future<void> toggleQuiet(bool on) async {
      await notifier.setQuietInClass(on);
      await planTaskNoticeBatch(container);
    }

    Widget? taken(ReminderKind kind, String title) =>
        providedByApp(context, ref, '$reminderPluginPrefix${kind.name}', title);

    Widget timed(ReminderKind kind, String title) {
      if (taken(kind, title) case final row?) return row;
      final on = choices.on[kind]!;
      final tile = SettingsTile(
        title: title,
        onTap: () => toggle(kind, !on),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _LeadMenu(
              title: title,
              value: choices.lead[kind]!,
              options: kind.leads,
              enabled: on,
              onSelected: (lead) => notifier.setLead(kind, lead),
            ),
            RucSwitch(value: on, onChanged: (v) => toggle(kind, v)),
          ],
        ),
      );
      return kind == focus ? SettingsSpotlight(child: tile) : tile;
    }

    // 磁贴上选了「关闭提醒」，开关开着也不会响：照实画成关。在这里打开时，阈值换回默认的。
    Future<void> toggleThreshold(ReminderKind kind, String tile, TileChoice option, bool off, bool on) async {
      if (on && off) {
        final configs = ref.read(tileConfigProvider.notifier);
        for (final slot in ref.read(todayTilesProvider)) {
          if (slot.members.contains(tile)) await configs.set(slot.key, tile, option.id, option.initial);
        }
      }
      await toggle(kind, on);
    }

    Widget threshold(ReminderKind kind, String title, String tile, TileChoice option, String? below) {
      if (taken(kind, title) case final row?) return row;
      final on = choices.on[kind]! && below != null;
      final c = context.colors;
      return SettingsTile(
        title: title,
        onTap: () => toggleThreshold(kind, tile, option, below == null, !on),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            RucSwitcher(
              fast: true,
              alignment: Alignment.centerRight,
              child: below == null
                  ? const SizedBox.shrink()
                  : Padding(
                      key: ValueKey(below),
                      padding: const EdgeInsets.only(right: Gap.s),
                      child: Text(below, style: context.type.rowMeta.copyWith(color: c.textSecondary)),
                    ),
            ),
            RucSwitch(value: on, onChanged: (v) => toggleThreshold(kind, tile, option, below == null, v)),
          ],
        ),
      );
    }

    return Scaffold(
      body: RucPage(
        title: l10n.reminderSettingsTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 放在一个 Column 里，一屏以外的也造出来：从设置搜索跳来时才找得到那一行。
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucExpand(
                open: !allowed,
                builder: (_) => _NotificationsOffBanner(
                    asked: ref.read(reminderSchedulerProvider).settings.permissionAsked),
              ),
              SettingsGroup(
                first: true,
                children: [
                  SettingsSwitchTile(
                    title: l10n.reminderQuietInClass,
                    subtitle: l10n.reminderQuietInClassNote,
                    value: choices.quietInClass,
                    onChanged: toggleQuiet,
                  ),
                ],
              ),
              SettingsGroup(
                label: l10n.reminderTimedLabel,
                children: [
                  timed(ReminderKind.classes, l10n.reminderClasses),
                  timed(ReminderKind.exams, l10n.reminderExams),
                  timed(ReminderKind.reservations, l10n.reminderReservations),
                  timed(ReminderKind.activities, l10n.reminderActivities),
                  timed(ReminderKind.library, l10n.reminderLibrary),
                  timed(ReminderKind.events, l10n.reminderEvents),
                  timed(ReminderKind.todos, l10n.reminderTodos),
                ],
              ),
              SettingsGroup(
                label: l10n.reminderChangeLabel,
                footer: l10n.reminderThresholdFooter,
                children: [
                  threshold(ReminderKind.balance, l10n.reminderBalance, 'balance', balanceAlertOption,
                      switch (thresholds.balance) { null => null, final v => yuanSign(v) }),
                  threshold(ReminderKind.power, l10n.reminderPower, 'power', powerAlertOption,
                      switch (thresholds.power) { null => null, final v => l10n.tileOptKwh(NumberFormat('0.#').format(v)) }),
                ],
              ),
              RucMaybe(
                child: mailboxes.isEmpty
                    ? null
                    : SettingsGroup(
                        label: l10n.reminderMail,
                        children: [
                          for (final a in mailboxes)
                            SettingsSwitchTile(
                              title: mailAccountName(l10n, a),
                              value: mailPrefs.notifies(a),
                              onChanged: (on) => toggleMail(a, on),
                            ),
                        ],
                      ),
              ),
              SettingsGroup(
                children: [
                  if (graduate)
                    taken(ReminderKind.grades, l10n.reminderGrades) ?? SettingsSwitchTile(
                      title: l10n.reminderGrades,
                      subtitle: l10n.reminderGradesNote,
                      value: choices.on[ReminderKind.grades]!,
                      onChanged: (v) => toggle(ReminderKind.grades, v),
                    ),
                  if (obe) ...[
                    taken(ReminderKind.homework, l10n.reminderHomework) ?? SettingsSwitchTile(
                      title: l10n.reminderHomework,
                      subtitle: l10n.reminderHomeworkNote,
                      value: choices.on[ReminderKind.homework]!,
                      onChanged: (v) => toggle(ReminderKind.homework, v),
                    ),
                    taken(ReminderKind.courseware, l10n.reminderCourseware) ?? SettingsSwitchTile(
                      title: l10n.reminderCourseware,
                      value: choices.on[ReminderKind.courseware]!,
                      onChanged: (v) => toggle(ReminderKind.courseware, v),
                    ),
                  ],
                  taken(ReminderKind.applications, l10n.reminderApplications) ?? SettingsSwitchTile(
                    title: l10n.reminderApplications,
                    value: choices.on[ReminderKind.applications]!,
                    onChanged: (v) => toggle(ReminderKind.applications, v),
                  ),
                  if (remi)
                    SettingsSwitchTile(
                      title: l10n.assistantName,
                      value: choices.on[ReminderKind.remi]!,
                      onChanged: (v) => toggle(ReminderKind.remi, v),
                    ),
                  SettingsSwitchTile(
                    title: l10n.reminderTasks,
                    value: choices.tasksOn,
                    onChanged: toggleTasks,
                  ),
                  if (allMiniApps.isNotEmpty)
                    SettingsTile(
                      title: l10n.settingsMiniApps,
                      onTap: () => pushManage(context, const PermissionAppsPage(permission: AppPermission.notify)),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 提前量：当前取值，点开在几档里选。提醒关着时灰掉。
class _LeadMenu extends StatelessWidget {
  const _LeadMenu({
    required this.title,
    required this.value,
    required this.options,
    required this.enabled,
    required this.onSelected,
  });

  final String title;
  final Duration value;
  final List<Duration> options;
  final bool enabled;
  final ValueChanged<Duration> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return RucMenu(
      semanticLabel: l10n.reminderLeadLabel(title),
      groups: [
        [
          for (final option in options)
            RucMenuItem(
              label: reminderLeadText(l10n, option),
              selected: option == value,
              onTap: () => onSelected(option),
            ),
        ],
      ],
      triggerBuilder: (context, toggle) => Semantics(
        button: true,
        enabled: enabled,
        label: l10n.reminderLeadLabel(title),
        excludeSemantics: true,
        child: InkWell(
          onTap: enabled ? toggle : null,
          customBorder: rucShape(Radii.control),
          child: AnimatedOpacity(
            opacity: enabled ? 1 : 0.4,
            duration: Motion.press,
            curve: Motion.pressCurve,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.s),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RucSwitcher(
                      fast: true,
                      alignment: Alignment.centerRight,
                      child: Text(reminderLeadText(l10n, value),
                          key: ValueKey(value), style: t.rowMeta.copyWith(color: c.textSecondary)),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.unfold_more_rounded, size: 18, color: c.textTertiary),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 系统里没允许发通知时顶上那一段。去系统设置里打开再回来，这一段要自己消失：
/// 回到前台时重新查一次。
class _NotificationsOffBanner extends ConsumerStatefulWidget {
  const _NotificationsOffBanner({required this.asked});

  /// 问过通知权限了：入口是去系统设置；没问过就在这里问。
  final bool asked;

  @override
  ConsumerState<_NotificationsOffBanner> createState() => _NotificationsOffBannerState();
}

class _NotificationsOffBannerState extends ConsumerState<_NotificationsOffBanner> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => ref.invalidate(notificationsAllowedProvider));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final scheduler = ref.read(reminderSchedulerProvider);
    final asked = widget.asked;
    return SettingsBanner(
      icon: Icons.notifications_off_rounded,
      title: l10n.reminderPermissionOffTitle,
      body: l10n.reminderPermissionOffBody,
      actionLabel: asked ? l10n.reminderOpenSystemSettings : l10n.reminderAllowNotifications,
      onAction: () async {
        if (asked) {
          await scheduler.port.openSettings();
        } else {
          await scheduler.settings.setPermissionAsked();
          await scheduler.port.request();
        }
        ref.invalidate(notificationsAllowedProvider);
      },
    );
  }
}
