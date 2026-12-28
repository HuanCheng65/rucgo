import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/citations.dart' show stripCites;
import '../../agent/long_answer.dart' show briefOf;
import '../../agent/tasks/task.dart';
import '../../agent/tasks/task_brief.dart';
import '../../agent/tasks/task_log.dart' show TaskRunEnd;
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/child_now.dart';
import '../../state/tasks.dart';
import '../async_view.dart';
import '../background_notice.dart';
import '../format.dart';
import '../settings/settings_widgets.dart';
import '../today/tiles/tile_specs.dart' show TodayNav, TodayNavScope;
import 'answer_markdown.dart' show plainText;
import 'child_looks.dart' show childStatus;
import 'remi.dart';
import 'spawned_page.dart';
import 'task_plan_sheet.dart' show upcomingText;

/// 「任务」：交给 Remi 的全部事情，按待处理、办理中、以后办理、已完成分组，点开是同一种任务页
/// （[SpawnedPage]）。
class TasksPage extends ConsumerStatefulWidget {
  const TasksPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TasksPage()));

  @override
  ConsumerState<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends ConsumerState<TasksPage> {
  /// 已完成的先只列这几项。
  static const _doneShown = 3;

  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    // 从设置进来时没有外壳的标签页可切；任务里的课表、校园卡入口那时不切标签页。
    final nav = TodayNavScope.maybeOf(context) ?? TodayNav(openCard: () {}, openTimetable: () {});
    return Scaffold(
      body: RucPage(
        title: l10n.tasksTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(taskListProvider),
            onRetry: () => ref.invalidate(taskListProvider),
            data: (all) => all.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: Gap.xxl),
                    child: RucMessage(text: l10n.tasksEmpty, detail: l10n.tasksEmptyNote),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RucMaybe(child: all.any((b) => b.task.active && b.task.exact) ? const BackgroundBanner() : null),
                      // 办完的从一组收起、到另一组展开；空了的一组连名字一起收走。
                      RucColumnChanges(children: _groups(l10n, nav, all)),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  List<Widget> _groups(L10n l10n, TodayNav nav, List<TaskBrief> all) {
    final groups = <Widget>[];
    for (final group in TaskGroup.values) {
      final briefs = [for (final b in all) if (b.group == group) b];
      if (briefs.isEmpty) continue;
      if (group == TaskGroup.later) briefs.sort(_soonest);
      final folded = group == TaskGroup.done && !_all && briefs.length > _doneShown;
      groups.add(
        // 上面那一组收走、这一组成了第一组：顶上的间距跟着收，不跳。
        AnimatedPadding(
          key: ValueKey(group),
          duration: Motion.of(context, Motion.enter),
          curve: Motion.enterCurve,
          padding: EdgeInsets.only(top: groups.isEmpty ? 0 : Gap.xl),
          child: SettingsGroup(
            label: switch (group) {
              TaskGroup.todo => l10n.tasksToDo,
              TaskGroup.working => l10n.tasksWorking,
              TaskGroup.later => l10n.tasksLater,
              TaskGroup.done => l10n.tasksDone,
            },
            first: true,
            children: [
              RucColumnChanges(
                children: [
                  for (final b in folded ? briefs.take(_doneShown) : briefs) _TaskRow(b, nav: nav, key: ValueKey(b.task.id)),
                  if (folded)
                    SettingsTile(
                      key: const ValueKey('all'),
                      title: l10n.tasksShowAll(briefs.length),
                      onTap: () => setState(() => _all = true),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return groups;
  }

  /// 最先办的在前，没有时刻的在后。
  static int _soonest(TaskBrief a, TaskBrief b) => switch ((a.next?.at, b.next?.at)) {
    (final x?, final y?) => x.compareTo(y),
    (null, null) => 0,
    (null, _) => 1,
    _ => -1,
  };
}

class _TaskRow extends ConsumerWidget {
  const _TaskRow(this.brief, {super.key, required this.nav});

  final TaskBrief brief;
  final TodayNav nav;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final TaskBrief(:task, :group, :last, :end) = brief;
    final line = switch (group) {
      TaskGroup.todo => _said(),
      TaskGroup.working => switch (ref.watch(spawnedNowProvider(task.id))) {
        final now? when now.stage == ChildStage.working => childStatus(l10n, now),
        _ => l10n.jobWorking,
      },
      TaskGroup.later => upcomingText(l10n, brief),
      TaskGroup.done when brief.cancelled => l10n.taskCancelled,
      TaskGroup.done when task.state == TaskState.invalid => l10n.taskInvalidShort,
      TaskGroup.done => formatMomentShort(l10n, brief.at),
    };
    final trailing = switch (group) {
      TaskGroup.working => const Remi(size: 24, mood: RemiMood.working),
      TaskGroup.todo => Text(
        switch (end) {
          TaskRunEnd.asking => l10n.jobAsking,
          TaskRunEnd.failed => l10n.jobFailed,
          TaskRunEnd.stopped => l10n.jobStopped,
          _ => l10n.jobToReview,
        },
        style: t.rowMeta.copyWith(
          color: end == TaskRunEnd.asking || end == TaskRunEnd.failed ? c.warning : c.textSecondary,
        ),
      ),
      _ => null,
    };
    return InkWell(
      onTap: () => unawaited(SpawnedPage.expand(context, id: task.id, name: task.name, nav: nav)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 72),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      task.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: group == TaskGroup.done ? t.body.copyWith(color: c.textPrimary) : t.rowTitle,
                    ),
                    if (line.isNotEmpty)
                      RucSwitcher(
                        fast: true,
                        alignment: AlignmentDirectional.topStart.resolve(Directionality.of(context)),
                        child: Text(
                          line,
                          key: ValueKey(line),
                          maxLines: group == TaskGroup.todo ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.rowMeta.copyWith(color: c.textSecondary),
                        ),
                      ),
                  ],
                ),
              ),
              RucSwitcher(
                resize: true,
                alignment: Alignment.centerRight,
                child: trailing == null
                    ? const SizedBox.shrink()
                    : Padding(key: ValueKey((group, end)), padding: const EdgeInsets.only(left: Gap.m), child: trailing),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 它问的、交来的那句话，排成一段。
  String _said() {
    final text = brief.last?.text ?? '';
    return plainText(briefOf(stripCites(text))).split('\n').where((l) => l.trim().isNotEmpty).join(' ').trim();
  }
}
