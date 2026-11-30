import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_plan.dart';
import '../../reminders/reminder_settings.dart';
import '../../state/dependencies.dart';
import '../../state/reminders.dart';
import '../card/card_format.dart';
import 'home_widgets_sheet.dart';
import 'settings_widgets.dart';

/// 提醒：各类提醒的开关，按时刻的几类还有提前量。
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
    final graduate = ref.watch(shownReminderKindsProvider).contains(ReminderKind.grades);
    // 还在查时当作允许：查完没允许再显示那一段，免得一进来先闪一下。
    final allowed = ref.watch(notificationsAllowedProvider).value ?? true;

    Future<void> toggle(ReminderKind kind, bool on) async {
      final scheduler = ref.read(reminderSchedulerProvider);
      if (on && !scheduler.settings.permissionAsked) {
        await scheduler.settings.setPermissionAsked();
        if (!await scheduler.port.enabled()) await scheduler.port.request();
        ref.invalidate(notificationsAllowedProvider);
      }
      await notifier.setOn(kind, on);
    }

    Widget timed(ReminderKind kind, String title) {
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
      return kind == focus ? _Spotlight(child: tile) : tile;
    }

    Widget threshold(ReminderKind kind, String title, String? below) {
      final on = choices.on[kind]!;
      final c = context.colors;
      return SettingsTile(
        title: title,
        onTap: () => toggle(kind, !on),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(below ?? l10n.tileOptNoAlert,
                style: context.type.rowMeta.copyWith(color: c.textSecondary)),
            const SizedBox(width: Gap.s),
            RucSwitch(value: on, onChanged: (v) => toggle(kind, v)),
          ],
        ),
      );
    }

    return Scaffold(
      body: RucPage(
        title: l10n.reminderSettingsTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          if (!allowed)
            _NotificationsOffBanner(
                asked: ref.read(reminderSchedulerProvider).settings.permissionAsked),
          SettingsGroup(
            label: l10n.reminderTimedLabel,
            children: [
              timed(ReminderKind.classes, l10n.reminderClasses),
              timed(ReminderKind.exams, l10n.reminderExams),
              timed(ReminderKind.reservations, l10n.reminderReservations),
              timed(ReminderKind.activities, l10n.reminderActivities),
            ],
          ),
          SettingsGroup(
            label: l10n.reminderChangeLabel,
            footer: l10n.reminderThresholdFooter,
            children: [
              threshold(ReminderKind.balance, l10n.reminderBalance,
                  switch (thresholds.balance) { null => null, final v => yuanSign(v) }),
              threshold(ReminderKind.power, l10n.reminderPower,
                  switch (thresholds.power) { null => null, final v => l10n.tileOptKwh(NumberFormat('0.#').format(v)) }),
            ],
          ),
          SettingsGroup(
            children: [
              if (graduate)
                SettingsTile(
                  title: l10n.reminderGrades,
                  subtitle: l10n.reminderGradesNote,
                  onTap: () => toggle(ReminderKind.grades, !choices.on[ReminderKind.grades]!),
                  trailing: RucSwitch(
                    value: choices.on[ReminderKind.grades]!,
                    onChanged: (v) => toggle(ReminderKind.grades, v),
                  ),
                ),
              SettingsTile(
                title: l10n.reminderApplications,
                onTap: () => toggle(ReminderKind.applications, !choices.on[ReminderKind.applications]!),
                trailing: RucSwitch(
                  value: choices.on[ReminderKind.applications]!,
                  onChanged: (v) => toggle(ReminderKind.applications, v),
                ),
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.widgetSectionLabel,
            children: [
              SettingsTile(
                title: l10n.widgetAddTitle,
                onTap: () => showHomeWidgetsSheet(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 进页面时底色亮起、再慢慢褪掉的一行，指出从别处要找的那一项。
class _Spotlight extends StatefulWidget {
  const _Spotlight({required this.child});

  final Widget child;

  @override
  State<_Spotlight> createState() => _SpotlightState();
}

class _SpotlightState extends State<_Spotlight> with SingleTickerProviderStateMixin {
  // 前一段亮着不动（页面推进来、用户看到它），后一段褪掉。
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: Motion.page + const Duration(milliseconds: 2000),
  )..forward();

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tint = context.colors.brand.withValues(alpha: 0.12);
    return AnimatedBuilder(
      animation: _fade,
      builder: (context, child) => ColoredBox(
        color: Color.lerp(tint, tint.withValues(alpha: 0), const Interval(0.45, 1, curve: Curves.easeOut).transform(_fade.value))!,
        child: child,
      ),
      child: widget.child,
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
          child: Opacity(
            opacity: enabled ? 1 : 0.4,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(reminderLeadText(l10n, value), style: t.rowMeta.copyWith(color: c.textSecondary)),
                  Icon(Icons.unfold_more_rounded, size: 18, color: c.textTertiary),
                ],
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
    final c = context.colors;
    final t = context.type;
    final scheduler = ref.read(reminderSchedulerProvider);
    final asked = widget.asked;
    return Container(
      margin: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.notifications_off_outlined, color: c.textPrimary),
          const SizedBox(width: Gap.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.reminderPermissionOffTitle, style: t.rowTitle),
                const SizedBox(height: Gap.xs),
                Text(l10n.reminderPermissionOffBody,
                    style: t.rowMeta.copyWith(color: c.textSecondary)),
                const SizedBox(height: Gap.s),
                RucTextButton(
                  label: asked ? l10n.reminderOpenSystemSettings : l10n.reminderAllowNotifications,
                  onPressed: () async {
                    if (asked) {
                      await scheduler.port.openSettings();
                    } else {
                      await scheduler.settings.setPermissionAsked();
                      await scheduler.port.request();
                    }
                    ref.invalidate(notificationsAllowedProvider);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
