/// 任务对话的卡片：后台那一次放出的卡记成数据（[recordOf]），打开任务对话时由数据重建
/// （[rebuildCard]），并把按下以后的结局记回记录。
library;

import 'dart:async';

import '../../l10n/l10n.dart';
import '../../systems/hall/hall.dart' show HallFormMatter;
import '../actions.dart';
import '../hall_filling.dart';
import '../intent_check.dart';
import '../results.dart';
import '../tool.dart';
import '../tools/format.dart';
import 'task.dart';
import 'task_application.dart';
import 'task_log.dart';
import 'task_store.dart';

/// 后台一步放出的一张卡记成什么。[tool] 是放出它的工具。只供看的（课表、成绩、余额）
/// 与随申请卡一起的须知不记，为空。
///
/// 报修单不在后台办：任务原话里要报修的，后台放出了报修单就是出了错，直接报出来。
TaskCardRecord? recordOf(AssistantCard card, {required String tool}) => switch (card) {
      SpaceBookedCard(:final booking) => BookedRecord(
          place: booking.slot.place,
          date: booking.slot.date,
          from: booking.slot.from,
          to: booking.slot.to,
          people: booking.slot.people,
          reservationId: switch (booking.record) {
            RoomRecord(:final reservation) => reservation.id,
            _ => null,
          },
        ),
      ActionResultCard(:final result) => DoneRecord(title: result.title, lines: result.lines, action: result.kind.name),
      PendingActionCard(:final action) =>
        ConfirmRecord(tool: tool, intent: action.confirm.intent, title: action.title, lines: action.lines),
      PendingBookingCard(:final booking) => ConfirmRecord(
          tool: tool,
          intent: booking.confirm.intent,
          title: booking.slot.place,
          lines: [cardSpan(dayOf(booking.slot.date).add(booking.slot.from), dayOf(booking.slot.date).add(booking.slot.to))],
        ),
      CancelBookingCard(:final cancellation) => switch (cancellation.pending) {
          final pending? => ConfirmRecord(tool: tool, intent: pending.intent, title: cancellation.place, lines: [cancellation.periodText]),
          null => DoneRecord(title: cancellation.place, lines: [cancellation.periodText], action: ActionKind.bookingCancel.name),
        },
      HallFillCard(:final filling) => filling.state == HallFillState.submitted
          ? DoneRecord(title: filling.matter.name, lines: const [], action: ActionKind.applicationSubmit.name)
          : ApplicationRecord(
              matterId: filling.matter.id,
              matter: filling.matter.name,
              appointmentId: filling.reserveId,
              form: snapshotForm(filling),
            ),
      TaskCard(:final handle) => DoneRecord(title: handle.task.name, lines: const [], action: ActionKind.taskCreate.name),
      MailDraftCard() => throw StateError('后台放出了邮件草稿：自动任务里没有邮箱的工具'),
      RepairFillCard() => throw StateError('后台放出了报修单：报修不在自动任务里办'),
      TaskConfirmCard() => throw StateError('后台放出了任务待确认卡：它只由记录重建'),
      CoursesCard() || GradesCard() || BalanceCard() || DeclarationCard() || LocationOffCard() || ChildCard() => null,
    };

/// 由一条记录重建卡片。[of] 与 [index] 认出这张卡（结局记回记录时用），[outcome] 是它
/// 后来的结局，没有为空。
///
/// 申请表那张要带着预约号重新打开表，所以是异步的；打开的表放进
/// [ToolContext.fillings]，这段对话里 Remi 也能接着填。
Future<AssistantCard> rebuildCard(
  TaskCardRecord record, {
  required AgentTask task,
  required DateTime of,
  required int index,
  required TaskStore store,
  required ToolContext context,
  required CardOutcome? outcome,
  required L10n l10n,
}) async {
  Future<void> settle(CardOutcome o) => store.append(task.id, TaskCardEntry(context.now, of: of, index: index, outcome: o));
  Future<void> resolved(CardOutcome o) async {
    final current = await store.get(task.id);
    if (current != null && current.pending > 0) await store.put(current.copyWith(pending: current.pending - 1));
    await settle(o);
  }

  switch (record) {
    case BookedRecord(:final place, :final date, :final from, :final to, :final people, :final reservationId):
      final result = ActionResult(
        kind: ActionKind.taskBooking,
        title: place,
        lines: [
          cardSpan(dayOf(date).add(from), dayOf(date).add(to)),
          if (people case final int n) l10n.taskPeople(n),
        ],
        describe: '自动任务「${task.name}」约下的 $place ${ymd(date)} ${clockOf(from)}-${clockOf(to)}',
        undo: reservationId == null
            ? null
            : () async {
                final reservation = (await context.data.reservations()).where((r) => r.id == reservationId).firstOrNull ??
                    (throw StateError('预约记录里已经没有这一条，可能已在别处取消'));
                await context.data.cancelReservation(reservation);
                await settle(CardOutcome.undone);
              },
      );
      if (outcome == CardOutcome.undone) result.state = ActionResultState.undone;
      return ActionResultCard(result);
    case ConfirmRecord(:final tool, :final intent, :final title, :final lines):
      final confirm = TaskConfirm(tool: tool, intent: intent, title: title, lines: lines);
      switch (outcome) {
        case CardOutcome.done:
          confirm.state = TaskConfirmState.pressed;
        case CardOutcome.declined:
          confirm.state = TaskConfirmState.declined;
        case CardOutcome.undone || null:
          // 按下的结局记回记录：按钮只在待确认时能按，只会来一次。
          void settled() {
            final o = switch (confirm.state) {
              TaskConfirmState.pressed => CardOutcome.done,
              TaskConfirmState.declined => CardOutcome.declined,
              TaskConfirmState.pending => null,
              TaskConfirmState.expired => throw StateError('任务对话里的待确认卡不会过期'),
            };
            if (o == null) return;
            confirm.removeListener(settled);
            unawaited(resolved(o));
          }
          confirm.addListener(settled);
      }
      return TaskConfirmCard(confirm);
    case ApplicationRecord(:final matterId, :final matter, :final appointmentId, :final form):
      if (outcome == CardOutcome.done) {
        return ActionResultCard(ActionResult(
          kind: ActionKind.applicationSubmit,
          title: matter,
          lines: const [],
          describe: '自动任务「${task.name}」的申请表「$matter」',
        ));
      }
      final hallMatter = HallFormMatter(id: matterId, name: matter, departments: const [], views: 0, guide: '', pcOnly: false);
      final HallFilling filling;
      try {
        filling = await HallFilling.start(hallMatter, context.data, reserveId: appointmentId, auth: context.auth, history: context.history);
        // 填不上的栏照样空着，卡片上标着必填，用户补。
        await fillFromTask(filling, form);
      } on Exception catch (error) {
        // 打不开（那一单已取消或过期、连不上）：任务对话照样打开，这张卡写明原因。
        return ActionResultCard(ActionResult(
          kind: ActionKind.applicationSubmit,
          title: matter,
          lines: [l10n.taskApplicationReopenFailed('$error')],
          describe: '自动任务「${task.name}」的申请表「$matter」',
        ));
      }
      context.fillings.open(matterId)?.stale = true;
      context.fillings.add(filling);
      context.refs.put('m', 'false:$matterId', hallMatter);
      // 用户在卡片上交上了：待确认的少一项，记下结局。
      void submitted() {
        if (filling.state != HallFillState.submitted) return;
        filling.removeListener(submitted);
        unawaited(resolved(CardOutcome.done));
      }
      filling.addListener(submitted);
      return HallFillCard(filling, ++filling.version);
    case MailRecord():
      throw StateError('任务记录里不该有邮件草稿');
    case DoneRecord(:final title, :final lines, :final action):
      return ActionResultCard(ActionResult(
        kind: ActionKind.values.byName(action),
        title: title,
        lines: lines,
        describe: '自动任务「${task.name}」办的：$title',
      ));
  }
}

/// 核对记录里最多带上最近这么多步【已办理】：再早的办过就办过了，不再影响这一步该不该办。
const taskDoneKept = 30;

/// 任务对话的核对记录：任务的原话（回答 Remi 提问的连同那个问题）、用户在任务对话里
/// 接着说的话、最近办成的几步，按先后。后台每次唤醒与打开任务对话时都重建一份。
CheckRecord taskCheckRecord(AgentTask task, List<TaskLogEntry> log) {
  final record = CheckRecord();
  for (final w in task.instruction) {
    recordUserWords(record, w);
  }
  final dones = [for (final e in log) if (e is TaskDoneEntry) e];
  final kept = dones.skip(dones.length > taskDoneKept ? dones.length - taskDoneKept : 0).toSet();
  for (final e in log) {
    switch (e) {
      case TaskAskEntry(:final question, :final at):
        record.userSaid(question, at: at);
      case TaskRunEntry(:final said, :final heard):
        for (final w in [?said, ...heard]) {
          recordUserWords(record, w);
        }
      case TaskDoneEntry(:final intent) when kept.contains(e):
        record.done(intent);
      case _:
        break;
    }
  }
  return record;
}

/// 用户说过的一句记进核对记录。
void recordUserWords(CheckRecord record, UserWords words) => switch (words.question) {
      final question? => record.answered(question: question, answer: words.text, at: words.at),
      null => record.userSaid(words.text, at: words.at),
    };
