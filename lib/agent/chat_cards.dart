/// 主对话的卡片怎么记进对话记录（[chatSnapshots]）、重开旧对话时怎么由记录重建
/// （[rebuildChatCard]）。
///
/// 与任务对话不同：卡片后来的变化（撤销、交上、暂不办理）由对话在按下时重记那一问的
/// 全部卡片（[ChatCardsEntry]），不另记结局；当时没按的待确认卡重开时已过期，按不了，
/// 要办就重新问 Remi。只有从预约转来的申请表带着预约号重新打开，仍可补交。
library;

import '../l10n/l10n.dart';
import '../systems/hall/hall.dart' show HallFormMatter;
import 'actions.dart';
import 'hall_filling.dart';
import 'mail_draft.dart';
import 'repair_filling.dart';
import 'results.dart';
import 'tasks/task_application.dart';
import 'tasks/task_log.dart';
import 'tool.dart';
import 'tools/format.dart';

/// 一问放出的卡此刻的样子。[tools] 与 [cards] 一一对应，是放出那张卡的工具。只供看的
/// （课表、成绩、余额）与随申请卡一起的须知不记。按了以后换上了结果的待确认卡，记
/// 换上的那几张。
List<CardSnapshot> chatSnapshots(List<AssistantCard> cards, List<String> tools) => [
      for (final (i, card) in cards.indexed) ..._snapshot(card, tools[i]),
    ];

List<CardSnapshot> _snapshot(AssistantCard card, String tool) {
  CardSnapshot confirm(String intent, String title, List<String> lines, {CardOutcome? outcome}) =>
      (record: ConfirmRecord(tool: tool, intent: intent, title: title, lines: lines), outcome: outcome);
  CardSnapshot done(String title, List<String> lines, ActionKind kind, {bool undone = false}) => (
        record: DoneRecord(title: title, lines: lines, action: kind.name),
        outcome: undone ? CardOutcome.undone : null,
      );
  List<CardSnapshot> resulting(ToolOutput? result) => [for (final c in result?.cards ?? const <AssistantCard>[]) ..._snapshot(c, tool)];

  return switch (card) {
    SpaceBookedCard(:final booking) => [
        (
          record: BookedRecord(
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
          outcome: booking.state == SpaceBookingState.undone ? CardOutcome.undone : null,
        ),
      ],
    ActionResultCard(:final result) => [
        done(result.title, result.lines, result.kind, undone: result.state == ActionResultState.undone),
      ],
    PendingActionCard(:final action) => switch (action.state) {
        PendingActionState.done => resulting(action.result),
        PendingActionState.declined => [confirm(action.confirm.intent, action.title, action.lines, outcome: CardOutcome.declined)],
        PendingActionState.pending || PendingActionState.running => [confirm(action.confirm.intent, action.title, action.lines)],
      },
    PendingBookingCard(:final booking) => switch (booking.state) {
        PendingBookingState.booked => resulting(booking.result),
        PendingBookingState.declined => [
            confirm(booking.confirm.intent, booking.slot.place, [_span(booking.slot)], outcome: CardOutcome.declined),
          ],
        PendingBookingState.pending || PendingBookingState.booking => [
            confirm(booking.confirm.intent, booking.slot.place, [_span(booking.slot)]),
          ],
      },
    CancelBookingCard(:final cancellation) => switch (cancellation.state) {
        CancellationState.cancelled => [done(cancellation.place, [cancellation.periodText], ActionKind.bookingCancel)],
        CancellationState.declined => [
            confirm(cancellation.pending!.intent, cancellation.place, [cancellation.periodText], outcome: CardOutcome.declined),
          ],
        CancellationState.pending || CancellationState.cancelling => [
            confirm(cancellation.pending!.intent, cancellation.place, [cancellation.periodText]),
          ],
      },
    HallFillCard(:final filling) => switch (filling.state) {
        HallFillState.submitted || HallFillState.revoking => [done(filling.matter.name, const [], ActionKind.applicationSubmit)],
        HallFillState.revoked => [done(filling.matter.name, const [], ActionKind.applicationSubmit, undone: true)],
        HallFillState.filling || HallFillState.submitting => [
            // 从预约转来的表带着预约号重开、仍可补交；别的已过期。
            if (filling.reserveId != null)
              (
                record: ApplicationRecord(
                  matterId: filling.matter.id,
                  matter: filling.matter.name,
                  appointmentId: filling.reserveId,
                  form: snapshotForm(filling),
                ),
                outcome: null,
              )
            else
              confirm('', filling.matter.name, const []),
          ],
      },
    RepairFillCard(:final filling) => switch (filling.state) {
        RepairFillState.submitted => [done(filling.form.name, const [], ActionKind.applicationSubmit)],
        RepairFillState.filling || RepairFillState.submitting => [confirm('', filling.form.name, const [])],
      },
    TaskCard(:final handle) => [done(handle.task.name, const [], ActionKind.taskCreate, undone: handle.deleted)],
    MailDraftCard(:final draft, :final version) => [
        (record: MailRecord(MailDraftData.of(draft, version: version)), outcome: null),
      ],
    TaskConfirmCard() => throw StateError('主对话里不该有任务待确认卡'),
    CoursesCard() || GradesCard() || BalanceCard() || DeclarationCard() || LocationOffCard() || AppBuildCard() => const [],
  };
}

String _span(BookedSlot slot) => cardSpan(dayOf(slot.date).add(slot.from), dayOf(slot.date).add(slot.to));

/// 由一张卡的记录重建。约下的空间带着预约编号、时段还没过的可以撤销；交过的、办过的只显示结果；
/// 没按的待确认卡已过期；从预约转来的申请表带着预约号重新打开，放进
/// [ToolContext.fillings]，用户补好仍可交，Remi 也能接着填。
Future<AssistantCard> rebuildChatCard(CardSnapshot snapshot, {required ToolContext context, required L10n l10n}) async {
  final (:record, :outcome) = snapshot;
  switch (record) {
    case BookedRecord(:final place, :final date, :final from, :final to, :final people, :final reservationId):
      final result = ActionResult(
        kind: ActionKind.spaceBooking,
        title: place,
        lines: [
          cardSpan(dayOf(date).add(from), dayOf(date).add(to)),
          if (people case final int n) l10n.taskPeople(n),
        ],
        describe: '以前的对话里约下的 $place ${ymd(date)} ${clockOf(from)}-${clockOf(to)}',
        // 时段已经过了的撤不了。
        undo: reservationId == null || !dayOf(date).add(to).isAfter(context.now)
            ? null
            : () async {
                // 编号只在一个系统里不重，连同日期与开始时刻一起对。
                final reservation = (await context.data.reservations())
                        .where((r) => r.id == reservationId && dayOf(r.date) == dayOf(date) && r.from == from)
                        .firstOrNull ??
                    (throw StateError('预约记录里已经没有这一条，可能已在别处取消'));
                await context.data.cancelReservation(reservation);
              },
      );
      if (outcome == CardOutcome.undone) result.state = ActionResultState.undone;
      return ActionResultCard(result);
    case ConfirmRecord(:final tool, :final intent, :final title, :final lines):
      final confirm = TaskConfirm(tool: tool, intent: intent, title: title, lines: lines, inTask: false);
      confirm.state = switch (outcome) {
        CardOutcome.done || CardOutcome.undone => TaskConfirmState.pressed,
        CardOutcome.declined => TaskConfirmState.declined,
        null => TaskConfirmState.expired,
      };
      return TaskConfirmCard(confirm);
    case ApplicationRecord(:final matterId, :final matter, :final appointmentId, :final form):
      final hallMatter = HallFormMatter(id: matterId, name: matter, departments: const [], views: 0, guide: '', pcOnly: false);
      final HallFilling filling;
      try {
        filling = await HallFilling.start(hallMatter, context.data, reserveId: appointmentId, auth: context.auth, history: context.history);
        // 填不上的栏照样空着，卡片上标着必填，用户补。
        await fillFromTask(filling, form);
      } on Exception catch (error) {
        // 打不开（那一单已取消或过期、连不上）：对话照样打开，这张卡写明原因。
        return ActionResultCard(ActionResult(
          kind: ActionKind.applicationSubmit,
          title: matter,
          lines: [l10n.taskApplicationReopenFailed('$error')],
          describe: '以前的对话里的申请表「$matter」',
        ));
      }
      context.fillings.open(matterId)?.stale = true;
      context.fillings.add(filling);
      context.refs.put('m', 'false:$matterId', hallMatter);
      return HallFillCard(filling, ++filling.version);
    case MailRecord(draft: final data):
      final drafts = context.drafts ?? (throw StateError('主对话都带着邮件草稿表'));
      final draft = drafts.restore(data);
      context.refs.put('dr', draft.id, draft);
      return MailDraftCard(draft, data.version);
    case DoneRecord(:final title, :final lines, :final action):
      final result = ActionResult(
        kind: ActionKind.values.byName(action),
        title: title,
        lines: lines,
        describe: '以前的对话里办的：$title',
      );
      if (outcome == CardOutcome.undone) result.state = ActionResultState.undone;
      return ActionResultCard(result);
  }
}
