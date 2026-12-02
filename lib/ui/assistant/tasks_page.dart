import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/tasks/task.dart';
import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/tasks.dart';
import '../async_view.dart';
import '../booking/room_timeline.dart' show clockText;
import '../settings/settings_widgets.dart';
import '../today/tiles/tile_specs.dart';
import 'assistant_page.dart';

/// 「自动任务」：Remi 建的任务（进行中、已结束）与每日后台模型调用上限。入口在 Remi
/// 的设置里。原有的提醒与「上课期间不通知」在设置 › 通知。
class TasksPage extends ConsumerWidget {
  const TasksPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TasksPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final tasks = ref.watch(tasksProvider);
    final settings = ref.watch(taskSettingsProvider);
    // 从设置进来时没有外壳的标签页可切；任务对话里的课表、校园卡入口那时不切标签页。
    final nav = TodayNavScope.maybeOf(context) ?? TodayNav(openCard: () {}, openTimetable: () {});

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
                  if (active.isEmpty && ended.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: Gap.xxl),
                      child: RucMessage(text: l10n.tasksEmpty, detail: l10n.tasksEmptyNote),
                    ),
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
