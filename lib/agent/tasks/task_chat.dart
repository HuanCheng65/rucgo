/// 任务对话：由记录重建界面上的几条与发给模型的历史。
///
/// 记录里只有文字与重建卡片要的数据；卡片背后的动作（撤销、按「预约」）在这里重新
/// 接上：撤销按记下的预约号现取记录、取消，并把次数退回给任务；待确认的现查现约。
library;

import 'dart:async';

import '../actions.dart';
import '../authorization.dart';
import '../chat.dart';
import '../results.dart';
import '../tool.dart';
import '../tools/format.dart';
import '../tools/space_book.dart';
import '../tools/space_search.dart';
import '../views.dart';
import 'task.dart';
import 'task_log.dart';
import 'task_store.dart';

/// 发给模型的历史：每次后台检查一问（`<task_run>`）一答（写给用户的话），接着问的一问
/// 一答。只留文字。
List<ChatMessage> taskHistory(List<TaskLogEntry> log) => [
      for (final e in log)
        ...switch (e) {
          TaskRunEntry(:final note, :final text) => [ChatMessage.user(note), ChatMessage.assistant(text)],
          TaskAskEntry(:final question, :final answer) => [ChatMessage.user(question), ChatMessage.assistant(answer)],
          // 卡片的结局由卡片自己在对话里报给模型（按的那一刻）；历史里不另记。
          TaskCardEntry() => const <ChatMessage>[],
        },
    ];

/// 由一次后台检查的记录重建它的卡片。[task] 是所属的任务（撤销要把次数退回给它）；
/// [outcome] 是这张卡后来的结局（见 [TaskCardEntry]），没有为空。卡片上再按的，结局记进
/// 记录。
AssistantCard? rebuildCard(
  TaskRunEntry entry, {
  required AgentTask task,
  required TaskStore store,
  required ToolContext context,
  required CardOutcome? outcome,
}) {
  Future<void> settle(CardOutcome o) => store.append(task.id, TaskCardEntry(context.now, of: entry.at, outcome: o));
  switch (entry.card) {
    case null:
      return null;
    case BookedRecord(:final place, :final date, :final from, :final to, :final meta, :final reservationId):
      final lines = ['${date.month}月${date.day}日 ${clockOf(from)}–${clockOf(to)}', if (meta.isNotEmpty) meta];
      final result = ActionResult(
        kind: ActionKind.taskBooking,
        title: place,
        lines: lines,
        describe: '自动任务「${task.name}」约下的 $place ${ymd(date)} ${clockOf(from)}-${clockOf(to)}',
        undo: reservationId == null
            ? null
            : () async {
                final reservation = (await context.data.reservations()).where((r) => r.id == reservationId).firstOrNull ??
                    (throw StateError('预约记录里已经没有这一条，可能已在别处取消'));
                await context.data.cancelReservation(reservation);
                // 撤销后任务继续执行：次数退回，结束了的重新开始。撤下的这一处记为说过：
                // 用户撤销是因为不合适，同一处同一段不再约。
                final current = await store.get(task.id) ?? task;
                final undone = [
                  for (final a in current.attempts)
                    if (a.key.contains('$place:${ymd(date)}') && a.done == true && !a.undone) a,
                ];
                await store.put(current.copyWith(
                  usesLeft: current.usesLeft + 1,
                  state: current.state == TaskState.ended ? TaskState.active : null,
                  attempts: [for (final a in current.attempts) if (undone.contains(a)) a.copyWith(undone: true) else a],
                  surfaced: [...current.surfaced, for (final a in undone) a.key],
                ));
                await settle(CardOutcome.undone);
              },
      );
      if (outcome == CardOutcome.undone) result.state = ActionResultState.undone;
      return ActionResultCard(result);
    case PendingRecord(:final place, :final building, :final date, :final from, :final to, :final meta, :final allow):
      final scope = task.scope;
      if (scope is! BookScope) throw StateError('待确认的预约所属的任务不是自动预约');
      final pending = PendingAction(
        kind: ActionKind.taskBooking,
        title: place,
        lines: ['${date.month}月${date.day}日 ${clockOf(from)}–${clockOf(to)}', if (meta.isNotEmpty) meta],
        confirm: PendingConfirm(intent: '预约 $place，${ymd(date)} ${clockOf(from)}-${clockOf(to)}', scope: allow),
        describe: '预约 $place ${ymd(date)} ${clockOf(from)}-${clockOf(to)}',
        run: () async {
          // 现查现约：从放卡片到按下可能过了很久，空位可能没了。
          final search = await const SpaceSearchTool().run(
            ToolArgs({'date': ymd(date), 'from': clockOf(from), 'to': clockOf(to), 'kind': building}),
            context,
          );
          final ref = [
            for (final MapEntry(:key, :value) in search.items.entries)
              if (value case SpaceItem(place: final p) when p == place) key,
          ].firstOrNull;
          if (ref == null) throw StateError('$place 这一段已经不空了');
          final step = await const SpaceBookTool().prepare(
            ToolArgs({
              'space': ref,
              'date': ymd(date),
              'from': clockOf(from),
              'to': clockOf(to),
              'participants': scope.participants,
              'purpose': ?scope.purpose,
            }),
            context,
          );
          if (step is! WriteStep) throw StateError('预约缺参数：${encodeToolResult((step as NoAction).output.data)}');
          final output = await step.execute();
          await _resolvePending(store, task.id);
          await settle(CardOutcome.done);
          return output;
        },
      );
      switch (outcome) {
        case CardOutcome.done:
          // 当时按「预约」约下了：重开时只显示结果（撤销到「我的预约」里去）。
          return ActionResultCard(ActionResult(kind: ActionKind.taskBooking, title: place, lines: pending.lines, describe: pending.describe));
        case CardOutcome.declined:
          pending.state = PendingActionState.declined;
        case CardOutcome.undone || null:
          // 按「暂不预约」：待确认的少一项，记下结局。按钮只在待确认时能按，只会来一次。
          void declined() {
            if (pending.state != PendingActionState.declined) return;
            pending.removeListener(declined);
            unawaited(_resolvePending(store, task.id).then((_) => settle(CardOutcome.declined)));
          }
          pending.addListener(declined);
      }
      return PendingActionCard(pending);
    case DoneRecord(:final title, :final lines, :final action):
      return ActionResultCard(ActionResult(
        kind: action == 'join' ? ActionKind.activityJoin : ActionKind.evaluationSubmit,
        title: title,
        lines: lines,
        describe: '自动任务「${task.name}」办的：$title',
      ));
  }
}

/// 待确认的处理掉一项（按了确认或暂不）。
Future<void> _resolvePending(TaskStore store, String id) async {
  final current = await store.get(id);
  if (current != null && current.pending > 0) await store.put(current.copyWith(pending: current.pending - 1));
}
