import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/tasks/task.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_plan.dart';
import '../../state/reminders.dart';
import '../../state/tasks.dart';
import '../async_view.dart';
import '../booking/room_timeline.dart' show clockText;
import '../settings/reminders_page.dart';
import '../settings/settings_widgets.dart';
import '../today/tiles/tile_specs.dart';
import 'assistant_page.dart';

/// 「自动任务」（原型第 5 屏）：进行中（用户建的）、默认（原有的提醒，标「系统」，点开
/// 是原来的提醒页，在那里开关、改提前量）、已结束，以及两项设置。入口在助手设置里，
/// 与「授权」并列；任务卡上的「修改」也到这里。
class TasksPage extends ConsumerWidget {
  const TasksPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TasksPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final tasks = ref.watch(tasksProvider);
    final settings = ref.watch(taskSettingsProvider);
    final choices = ref.watch(reminderChoicesProvider);
    final shown = ref.watch(shownReminderKindsProvider);
    // 从设置进来时没有外壳的标签页可切；任务对话里的课表、校园卡入口那时不切标签页。
    final nav = TodayNavScope.maybeOf(context) ?? TodayNav(openCard: () {}, openTimetable: () {});
    void reminders([ReminderKind? focus]) =>
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RemindersPage(focus: focus)));
    String onOff(ReminderKind kind, String on) => choices.on[kind]! ? on : l10n.taskReminderOff;
    final others = [for (final k in shown) if (!_featured.contains(k)) k];

    return Scaffold(
      body: RucPage(
        title: l10n.tasksTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: tasks,
            onRetry: () => ref.invalidate(tasksProvider),
            data: (all) {
              final active = [for (final t in all) if (t.active) t];
              final ended = [for (final t in all) if (!t.active && t.state == TaskState.ended) t];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (active.isNotEmpty)
                    SettingsGroup(
                      label: l10n.tasksActive,
                      children: [
                        for (final t in active)
                          SettingsTile(
                            title: t.name,
                            subtitle: _meta(l10n, t),
                            trailing: _Pill(task: t),
                            onTap: () => AssistantPage.openTask(context, nav, t.id),
                          ),
                      ],
                    ),
                  SettingsGroup(
                    label: l10n.tasksDefault,
                    children: [
                      if (shown.contains(ReminderKind.classes))
                        SettingsTile(
                          title: l10n.taskReminderClasses,
                          subtitle: onOff(ReminderKind.classes, l10n.taskReminderLead(_lead(l10n, choices.lead[ReminderKind.classes]!))),
                          trailing: const _SystemPill(),
                          onTap: () => reminders(ReminderKind.classes),
                        ),
                      if (shown.contains(ReminderKind.grades))
                        SettingsTile(
                          title: l10n.taskReminderGrades,
                          subtitle: onOff(ReminderKind.grades, l10n.taskReminderOn),
                          trailing: const _SystemPill(),
                          onTap: () => reminders(ReminderKind.grades),
                        ),
                      SettingsTile(
                        title: l10n.taskReminderMoney,
                        subtitle: choices.on[ReminderKind.balance]! || choices.on[ReminderKind.power]!
                            ? l10n.taskReminderOn
                            : l10n.taskReminderOff,
                        trailing: const _SystemPill(),
                        onTap: () => reminders(ReminderKind.power),
                      ),
                      if (others.isNotEmpty)
                        SettingsTile(
                          title: l10n.taskRemindersMore(others.length),
                          subtitle: [for (final k in others) _kindName(l10n, k)].join(l10n.listSeparator),
                          onTap: reminders,
                        ),
                    ],
                  ),
                  if (ended.isNotEmpty)
                    SettingsGroup(
                      label: l10n.tasksEnded,
                      children: [
                        for (final t in ended.reversed)
                          SettingsTile(
                            title: t.name,
                            subtitle: l10n.taskEndedOn(t.lastCheck ?? t.created),
                            onTap: () => AssistantPage.openTask(context, nav, t.id),
                          ),
                      ],
                    ),
                  SettingsGroup(
                    label: l10n.tasksSettings,
                    children: [
                      SettingsSwitchTile(
                        title: l10n.tasksQuietInClass,
                        subtitle: l10n.tasksQuietInClassNote,
                        value: settings.quietInClass,
                        onChanged: ref.read(taskSettingsProvider.notifier).setQuietInClass,
                      ),
                      SettingsTile(
                        title: l10n.tasksBudget,
                        subtitle: l10n.tasksBudgetNote(settings.usedToday),
                        value: l10n.tasksBudgetValue(settings.budget),
                        onTap: () => _pickBudget(context, ref, settings.budget),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// 默认组里单独列一行的几类，其余合进「其他 N 项」。
  static const _featured = {ReminderKind.classes, ReminderKind.grades, ReminderKind.balance, ReminderKind.power};

  static String _lead(L10n l10n, Duration d) =>
      d.inHours >= 1 && d.inMinutes % 60 == 0 ? l10n.reminderLeadHours(d.inHours) : l10n.reminderLeadMinutes(d.inMinutes);

  static String _kindName(L10n l10n, ReminderKind k) => switch (k) {
        ReminderKind.classes => l10n.taskReminderClasses,
        ReminderKind.reservations => l10n.taskReminderReservations,
        ReminderKind.activities => l10n.taskReminderActivities,
        ReminderKind.balance || ReminderKind.power => l10n.taskReminderMoney,
        ReminderKind.grades => l10n.taskReminderGrades,
        ReminderKind.applications => l10n.taskReminderApplications,
        ReminderKind.exams => l10n.taskReminderExams,
      };

  /// 「自动预约 · 下次检查 18:40 · 12月4日 12:00 结束」。
  static String _meta(L10n l10n, AgentTask t) {
    final action = switch (t.action) {
      TaskAction.notify => l10n.taskActionNotifyShort,
      TaskAction.review => l10n.taskActionReviewShort,
      TaskAction.auto => switch (t.scope) {
          BookScope() => l10n.taskActionBookShort,
          JoinScope() => l10n.taskActionJoinShort,
          EvaluationScope() || null => l10n.taskActionAutoShort,
        },
    };
    final now = DateTime.now();
    final next = switch (t.schedule) {
      final TaskSchedule s => s.next(t.lastCheck ?? t.created),
      // 相对课表的：排好通知的写下一次通知；到点查的时刻要课表，这里不算。
      null when t.classTrigger != null => t.planned.where((p) => p.at.isAfter(now)).firstOrNull?.at,
      null => (t.lastCheck ?? now).add(const Duration(hours: 2)),
    };
    String clock(DateTime d) => clockText(Duration(hours: d.hour, minutes: d.minute));
    return [
      action,
      if (next != null) l10n.taskNextCheck(next.day == now.day ? clock(next) : '${l10n.taskDay(next)} ${clock(next)}'),
      if (t.until case final u?) l10n.taskEndsAt('${l10n.taskDay(u)} ${clock(u)}'),
    ].join(' · ');
  }

  Future<void> _pickBudget(BuildContext context, WidgetRef ref, int current) async {
    final l10n = L10n.of(context);
    final picked = await showRucSheet<int>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: l10n.tasksBudget,
        children: [
          for (final (i, b) in taskBudgets.indexed)
            RucSheetGroupItem(
              first: i == 0,
              last: i == taskBudgets.length - 1,
              child: RucSheetOption(
                label: l10n.tasksBudgetValue(b),
                selected: b == current,
                onTap: () => Navigator.of(sheet).pop(b),
              ),
            ),
        ],
      ),
    );
    if (picked != null) await ref.read(taskSettingsProvider.notifier).setBudget(picked);
  }
}

/// 行尾的状态：待确认几项（警示）、检查没成功（警示）、进行中。
class _Pill extends StatelessWidget {
  const _Pill({required this.task});

  final AgentTask task;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final (text, fg, bg) = task.pending > 0
        ? (l10n.taskPending(task.pending), c.warning, c.warning.withValues(alpha: 0.14))
        : task.failures >= AgentTask.failureLimit
            ? (l10n.taskFailing, c.warning, c.warning.withValues(alpha: 0.14))
            : (l10n.taskRunning, c.positive, c.positive.withValues(alpha: 0.14));
    return _PillBox(text: text, fg: fg, bg: bg);
  }
}

class _SystemPill extends StatelessWidget {
  const _SystemPill();

  @override
  Widget build(BuildContext context) =>
      _PillBox(text: L10n.of(context).taskSystem, fg: context.colors.textSecondary, bg: context.colors.surfaceMuted);
}

class _PillBox extends StatelessWidget {
  const _PillBox({required this.text, required this.fg, required this.bg});

  final String text;
  final Color fg;
  final Color bg;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 3),
        decoration: ShapeDecoration(color: bg, shape: rucShape(Radii.inner)),
        child: Text(text, style: context.type.badge.copyWith(color: fg, fontWeight: FontWeight.w600)),
      );
}
