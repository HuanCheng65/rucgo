/// 一个任务现在怎么样了：任务列表、主对话里的卡片、任务页都看这一份。由任务与它记录末尾的几条算出来，
/// 不用读完整段对话。
library;

import 'package:flutter/foundation.dart' show immutable;

import 'task.dart';
import 'task_log.dart';
import 'task_result.dart' show nothingNew;
import 'task_runner.dart' show TaskRunner;
import 'task_store.dart';

/// 任务列表的几组。
enum TaskGroup {
  /// 等用户回答、查看，或没有办成。
  todo,
  working,

  /// 到时间、有新记录时再办。
  later,
  done,
}

/// 下一次什么时候办。等新记录的、课表还没取到的没有时刻；[reason] 是 Remi 自己定的那次写的。
typedef TaskUpcoming = ({DateTime? at, String? reason});

@immutable
class TaskBrief {
  const TaskBrief(this.task, {this.last, this.end, this.reviewed = false, this.next, this.cancelled = false, this.busy = false});

  final AgentTask task;

  /// 最近有内容的那一次；一次都没有记完的为空。
  final TaskRunEntry? last;

  /// 最近一次怎么结束的。交办以后一次都没记完的是停在了半路；还没到时间办的为空。
  final TaskRunEnd? end;

  /// 最近一次以后，用户按过「完成」。
  final bool reviewed;

  final TaskUpcoming? next;

  /// 用户取消了以后的办理，之后也没有再办过。
  final bool cancelled;

  final bool busy;

  TaskGroup get group {
    if (busy) return TaskGroup.working;
    if (task.state == TaskState.invalid || cancelled) return TaskGroup.done;
    if (!reviewed && end == TaskRunEnd.asking) return TaskGroup.todo;
    if (next != null) return TaskGroup.later;
    if (reviewed || task.isReminder && end != TaskRunEnd.failed) return TaskGroup.done;
    return switch (end) {
      TaskRunEnd.done || TaskRunEnd.failed => TaskGroup.todo,
      // 用户自己叫停的不用再处理；办到一半 App 关了的要用户决定接不接着办。
      TaskRunEnd.stopped => last == null ? TaskGroup.todo : TaskGroup.done,
      TaskRunEnd.asking || null => TaskGroup.done,
    };
  }

  /// 最后动过它的时刻。
  DateTime get at => cancelled ? task.cancelledAt! : last?.at ?? task.created;

  /// [sessions] 是课表里的课，没有取到为空。
  static Future<TaskBrief> read(TaskStore store, AgentTask task, {bool busy = false, List<ClassSession>? sessions}) async {
    if (task.state == TaskState.invalid) return TaskBrief(task);
    final tail = await store.tail(task.id, (e) => e is TaskRunEntry && !nothingNew(e));
    final last = tail.whereType<TaskRunEntry>().where((e) => !nothingNew(e)).firstOrNull;
    return TaskBrief(
      task,
      last: last,
      end: switch (last) {
        null => task.spawned ? TaskRunEnd.stopped : null,
        // 等用户确认的几步都按过了。
        TaskRunEntry(end: TaskRunEnd.asking, options: []) when task.pending == 0 => null,
        final e => e.end,
      },
      reviewed: tail.lastIndexWhere((e) => e is TaskReviewedEntry) > tail.lastIndexWhere((e) => e is TaskResultEntry),
      next: _next(task, sessions),
      cancelled: switch (task) {
        AgentTask(state: TaskState.cancelled, :final cancelledAt?) => last == null || !cancelledAt.isBefore(last.at),
        _ => false,
      },
      busy: busy,
    );
  }

  static TaskUpcoming? _next(AgentTask task, List<ClassSession>? sessions) {
    final at = task.isReminder
        ? [?task.scheduled, for (final p in task.planned) p.at, ?TaskRunner.upcoming(task, sessions)].fold<DateTime?>(
            null, (a, b) => a == null || b.isBefore(a) ? b : a)
        : TaskRunner.upcoming(task, sessions);
    if (!task.active) return null;
    if (at != null) return (at: at, reason: task.next?.at == at ? task.next!.reason : null);
    return task.wakes.any((w) => w is EventWake || w is ClassWake) ? (at: null, reason: null) : null;
  }
}
