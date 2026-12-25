/// 单独在办的一件事（`agent/agents.dart`）现在怎么样了：主对话的卡片、输入条上方的小条、它自己的页面都看这一份。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/results.dart' show StepTopic, StepsTopic;
import '../agent/tasks/task_log.dart';
import '../agent/tools/todo.dart' show WorkProgress, WorkSteps, workProgress;
import 'tasks.dart';

enum ChildStage {
  working,

  /// 停下来等用户回答。
  asking,
  done,

  /// 用户叫停的，或办到一半 App 关了。
  stopped,
  failed,
}

@immutable
class ChildNow {
  const ChildNow(this.stage, {this.step, this.progress, this.telling = false});

  final ChildStage stage;

  /// 正在做的那一步，还没动手为空。
  final StepTopic? step;

  /// 列了清单的，办到第几步。
  final WorkProgress? progress;

  /// 办完了，主对话的 Remi 正在看结果，还没有告诉用户。
  final bool telling;

  @override
  bool operator ==(Object other) =>
      other is ChildNow && other.stage == stage && identical(other.step, step) && other.progress == progress && other.telling == telling;

  @override
  int get hashCode => Object.hash(stage, identityHashCode(step), progress, telling);
}

/// 主对话启动、单独办的那件（任务编号）。还没读出来为空。
final spawnedNowProvider = Provider.autoDispose.family<ChildNow?, String>((ref, id) {
  final all = ref.watch(runningTasksProvider);
  final running = all.find(id);
  void changed() => ref.invalidateSelf();
  all.addListener(changed);
  running?.addListener(changed);
  ref.onDispose(() {
    all.removeListener(changed);
    running?.removeListener(changed);
  });
  if (all.busy(id)) {
    final steps = running?.reply?.steps ?? const [];
    return ChildNow(
      ChildStage.working,
      step: steps.where((s) => s.topic is! StepsTopic).lastOrNull?.topic,
      progress: workProgress(switch (WorkSteps.stepsIn([for (final s in steps.toList().reversed) s.call])) {
        [] => running?.unfinished ?? const [],
        final list => list,
      }),
    );
  }
  final end = all.ended(id) ?? switch (ref.watch(_savedEndProvider(id))) {
    AsyncData(:final value) => value,
    _ => null,
  };
  return switch (end) {
    TaskRunEnd.done => ChildNow(ChildStage.done, telling: all.handling.contains(id)),
    TaskRunEnd.asking => const ChildNow(ChildStage.asking),
    TaskRunEnd.stopped => const ChildNow(ChildStage.stopped),
    TaskRunEnd.failed => const ChildNow(ChildStage.failed),
    null => null,
  };
}, name: 'spawnedNow');

/// 记录里最后一次怎么结束的。一次都没记完的，是办到一半 App 关了。
final _savedEndProvider = FutureProvider.autoDispose.family<TaskRunEnd, String>(
  (ref, id) async =>
      (await ref.watch(taskStoreProvider).log(id)).whereType<TaskRunEntry>().lastOrNull?.end ?? TaskRunEnd.stopped,
  name: 'spawnedEnd',
);
