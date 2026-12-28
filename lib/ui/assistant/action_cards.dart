import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/actions.dart';
import '../../agent/authorization.dart';
import '../../agent/hall_filling.dart';
import '../../agent/hall_history.dart';
import '../../agent/repair_filling.dart';
import '../../agent/tasks/task.dart';
import '../../agent/results.dart';
import '../../agent/tool.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../systems/hall/form.dart';
import '../../systems/booking/booking.dart' show UseType;
import '../../systems/hall/hall.dart';
import '../../systems/repair/repair.dart' show RepairField;
import '../async_view.dart';
import '../background_notice.dart';
import '../booking/room_timeline.dart' show clockText;
import '../browser/browser.dart' show openInApp;
import '../failure.dart';
import '../format.dart';
import '../hall/hall_date_field.dart';
import '../repair/repair_photos.dart';
import 'result_cards.dart';
import 'task_plan_sheet.dart' show confirmTaskCancel;

part 'hall_fill_sheets.dart';

/// 卡片上的一步出错：要登录的去登录，其余把学校系统的原话以对话框给出（不可逆操作
/// 的结果必须读到）。
Future<void> _report(BuildContext context, WidgetRef ref, Object error, {required String title}) async {
  if (!context.mounted || error is ActionDeclined) return;
  final l10n = L10n.of(context);
  if (error case SessionExpired(:final system)) {
    await signIn(context, ref, system);
    return;
  }
  final body = switch (error) {
    final HallFieldErrors e => e.texts.isEmpty ? e.message : e.texts.join('\n'),
    _ => errorReason(l10n, error),
  };
  await showRucNotice(context, title: title, body: body, close: l10n.actionClose);
}

/// 组件里的操作出错时也这样报，见 view_components.dart。
Future<void> reportCardError(BuildContext context, WidgetRef ref, Object error, {required String title}) =>
    _report(context, ref, error, title: title);

String _range(Duration from, Duration to) => '${clockText(from)}–${clockText(to)}';

/// 状态一行：图标加文字。已预约、已提交用绿色，撤销、取消以后用最弱一级的灰。
class _Status extends StatelessWidget {
  const _Status({super.key, required this.text, required this.positive});

  final String text;
  final bool positive;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final color = positive ? c.positive : c.textTertiary;
    return Row(
      children: [
        Icon(positive ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded, size: 18, color: color),
        const SizedBox(width: Gap.xs + 2),
        Expanded(child: Text(text, style: t.rowMeta.copyWith(color: color))),
      ],
    );
  }
}

/// 卡片标题行右侧那一格：「待确认」办成「撤销」、按下以后转圈、撤完没有了，都在原地淡换，
/// 标题行的高度跟着滑过去。没有东西时也要放着它，最后那一样才有得退场。
class CardCorner extends StatelessWidget {
  const CardCorner(this.child, {super.key, this.resize = true});

  final Widget? child;

  /// 外面按固有高度排版（时间线的一段）时关掉，由外面那层改高度。
  final bool resize;

  @override
  Widget build(BuildContext context) => RucSwitcher(
        resize: resize,
        alignment: Alignment.centerRight,
        child: child ?? const SizedBox.shrink(),
      );
}

/// 撤销、作废以后整张变灰：字色一起过渡，不是一下子暗掉。[builder] 拿到的 `tint` 把平常的
/// 颜色换成此刻的。过渡的是「灰了多少」，换深浅色时颜色照旧直接换。
class FadedTint extends StatelessWidget {
  const FadedTint({super.key, required this.faded, required this.builder});

  final bool faded;
  final Widget Function(BuildContext context, Color Function(Color normal) tint) builder;

  @override
  Widget build(BuildContext context) {
    final grey = context.colors.textTertiary;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: faded ? 1 : 0),
      duration: Motion.enter,
      curve: Motion.enterCurve,
      builder: (context, t, _) => builder(context, (normal) => Color.lerp(normal, grey, t)!),
    );
  }
}

/// 待确认卡片标题行右侧的状态：警示色的「待确认」。
class _PendingTag extends StatelessWidget {
  const _PendingTag();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.only(left: Gap.s, right: Gap.xl - Gap.s),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: c.warning),
          const SizedBox(width: Gap.xs),
          Text(L10n.of(context).assistantPending, style: t.rowMeta.copyWith(color: c.warning)),
        ],
      ),
    );
  }
}

/// 「始终允许……」勾选行：浅底圆角块，左边方框，右边两行字。勾上以后，这一步办成时
/// 记一条规则。
class _AlwaysAllow extends StatelessWidget {
  const _AlwaysAllow({required this.pending, required this.enabled});

  final PendingConfirm pending;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final scope = pending.scope!;
    return ListenableBuilder(
      listenable: pending,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
        child: Material(
          color: c.surfaceMuted,
          shape: rucShape(Radii.control),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? pending.toggleAllow : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.s + 2),
              child: Row(
                children: [
                  RucTick(on: pending.allow, size: 20, square: true),
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(allowLabel(l10n, scope), style: t.body),
                        Text(l10n.assistantAlwaysAllowNote, style: t.rowMeta.copyWith(color: c.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 卡片上「始终允许」那一句：始终允许预约新图书馆研讨室、始终允许提交在读证明。
String allowLabel(L10n l10n, AllowScope scope) => switch (scope.action) {
      AllowAction.book => l10n.assistantAlwaysAllowBook('${scope.place ?? ''}${scope.subject}'),
      AllowAction.submit => l10n.assistantAlwaysAllowSubmit(scope.subject),
      AllowAction.joinActivity => l10n.assistantAlwaysAllowJoin(scope.subject),
    };

/// 待确认卡片底部的两个键：主键写动作，次键「暂不……」。
class _ConfirmButtons extends StatelessWidget {
  const _ConfirmButtons({super.key, required this.confirm, required this.decline, required this.busy, this.onConfirm, this.onDecline});

  final String confirm;
  final String decline;
  final bool busy;
  final VoidCallback? onConfirm;
  final VoidCallback? onDecline;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Expanded(child: RucButton(label: confirm, primary: true, busy: busy, onPressed: busy ? null : onConfirm)),
          const SizedBox(width: Gap.s),
          Expanded(child: RucButton(label: decline, muted: true, onPressed: busy ? null : onDecline)),
        ],
      );
}

/// 一段预约：大号的起止时刻、日期、地点与人数，底部状态。[void_] 为真时整张变灰。
class _SlotBody extends StatelessWidget {
  const _SlotBody({required this.slot, required this.place, this.periodText, required this.faded, required this.bottom});

  final BookedSlot? slot;
  final String place;
  final String? periodText;
  final bool faded;
  final Widget bottom;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final slot = this.slot;
    final people = slot?.people;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FadedTint(
            faded: faded,
            builder: (context, tint) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (slot != null)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(_range(slot.from, slot.to), style: t.figureL.copyWith(color: tint(c.textPrimary))),
                  )
                else if (periodText case final String text when text.isNotEmpty)
                  Text(text, style: t.heading.copyWith(color: tint(c.textPrimary))),
                const SizedBox(height: Gap.s),
                Text(
                  people == null ? place : l10n.assistantCardPlacePeople(place, people),
                  style: t.rowTitle.copyWith(color: tint(c.textPrimary)),
                ),
              ],
            ),
          ),
          const SizedBox(height: Gap.m),
          bottom,
        ],
      ),
    );
  }
}

String? _dayLabel(L10n l10n, BookedSlot? slot) => slot == null ? null : formatDate(l10n, slot.date);

/// 助手约下的一段，右上角「撤销」。撤销后整张变灰，状态换成「已撤销，该时段已释放」。
class SpaceBookedView extends ConsumerWidget {
  const SpaceBookedView(this.card, {super.key});

  final SpaceBookedCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final booking = card.booking;
    return ListenableBuilder(
      listenable: booking,
      builder: (context, _) {
        final undone = booking.state == SpaceBookingState.undone;
        return RucCard(
          title: _dayLabel(l10n, booking.slot)!,
          action: CardCorner(switch (booking.state) {
            SpaceBookingState.booked when booking.canUndo => RucTextButton(
                label: l10n.assistantUndo,
                onPressed: () async {
                  try {
                    await booking.undo();
                  } on Object catch (error) {
                    if (context.mounted) await _report(context, ref, error, title: l10n.assistantUndoFailed);
                  }
                },
              ),
            SpaceBookingState.undoing => const Padding(
                padding: EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
                child: RucDelayedSpinner(size: 16),
              ),
            _ => null,
          }),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SlotBody(
                slot: booking.slot,
                place: booking.slot.place,
                faded: undone,
                bottom: RucSwitcher(
                  resize: true,
                  alignment: Alignment.centerLeft,
                  child: _Status(
                    key: ValueKey(undone),
                    text: undone ? l10n.assistantBookingUndone : l10n.assistantBooked,
                    positive: !undone,
                  ),
                ),
              ),
              RucMaybe(
                child: switch (booking.purpose) {
                  final PurposeChoice purpose when !undone => Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.s),
                      child: RucFieldRow(
                        label: l10n.assistantPurpose,
                        value: purpose.current.name,
                        onTap: booking.canChangePurpose ? () => _pickPurpose(context, ref, booking, purpose) : null,
                      ),
                    ),
                  _ => null,
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 授权关没放行的一段预约：标题行「待确认」，底部「预约」「暂不预约」，有始终允许时
/// 带勾选行。按了「预约」约成以后，整张换成约下的那张卡（能撤销），或约下后要接着
/// 填的申请卡。
class PendingBookingView extends ConsumerWidget {
  const PendingBookingView(this.card, {super.key});

  final PendingBookingCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final booking = card.booking;
    return ListenableBuilder(
      listenable: booking,
      // 办成以后整张换成约下的那张：原地淡换，高度滑过去。
      builder: (context, _) => RucSwitcher(resize: true, child: _content(context, ref)),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final booking = card.booking;
    if (booking.result case final ToolOutput output) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, card) in output.cards.indexed) ...[
            if (i > 0) const SizedBox(height: Gap.m),
            ResultCard(card: card),
          ],
        ],
      );
    }
    final declined = booking.state == PendingBookingState.declined;
    final meta = [
      if (booking.participants.isNotEmpty) l10n.assistantWith(booking.participants.join(l10n.listSeparator)),
      if (booking.purpose case final String purpose) l10n.assistantPurposeIs(purpose),
    ].join(' · ');
    return RucCard(
      title: _dayLabel(l10n, booking.slot)!,
      action: CardCorner(declined ? null : const _PendingTag()),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SlotBody(
            slot: booking.slot,
            place: booking.slot.place,
            faded: declined,
            bottom: meta.isEmpty
                ? const SizedBox.shrink()
                : FadedTint(
                    faded: declined,
                    builder: (context, tint) => Text(meta, style: t.rowMeta.copyWith(color: tint(c.textSecondary))),
                  ),
          ),
          RucMaybe(
            child: booking.confirm.scope != null && !declined
                ? _AlwaysAllow(pending: booking.confirm, enabled: !booking.busy)
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
            child: RucSwitcher(
              resize: true,
              alignment: Alignment.centerLeft,
              child: declined
                  ? Padding(
                      key: const ValueKey('declined'),
                      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                      child: _Status(text: l10n.assistantNotBooked, positive: false),
                    )
                  : _ConfirmButtons(
                      key: const ValueKey('buttons'),
                      confirm: l10n.assistantBook,
                      decline: l10n.assistantNotNowBook,
                      busy: booking.busy,
                      onConfirm: () async {
                        try {
                          await booking.book();
                        } on Object catch (error) {
                          if (context.mounted) await _report(context, ref, error, title: l10n.assistantBookFailed);
                        }
                      },
                      onDecline: booking.decline,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 第 2 期各写操作在卡片上的字：主键、次键、办成后的状态、撤回键、撤回后的状态。
({String confirm, String decline, String done, String? undo, String? undone, String failed}) actionLabels(
        L10n l10n, ActionKind kind) =>
    switch (kind) {
      ActionKind.activityJoin => (
          confirm: l10n.assistantActivityJoin,
          decline: l10n.assistantActivityNotNow,
          done: l10n.assistantActivityJoined,
          undo: l10n.assistantActivityCancel,
          undone: l10n.assistantActivityCancelled,
          failed: l10n.assistantActivityJoinFailed,
        ),
      ActionKind.visitorBook => (
          confirm: l10n.assistantVisitorBook,
          decline: l10n.assistantVisitorNotNow,
          done: l10n.assistantVisitorBooked,
          undo: l10n.assistantVisitorCancel,
          undone: l10n.assistantVisitorCancelled,
          failed: l10n.assistantVisitorFailed,
        ),
      ActionKind.cardLoss => (
          confirm: l10n.assistantCardLoss,
          decline: l10n.assistantCardLossNotNow,
          done: l10n.assistantCardLost,
          undo: l10n.assistantCardUnloss,
          undone: l10n.assistantCardUnlost,
          failed: l10n.assistantCardLossFailed,
        ),
      ActionKind.cardUnloss => (
          confirm: l10n.assistantCardUnloss,
          decline: l10n.assistantCardUnlossNotNow,
          done: l10n.assistantCardUnlost,
          undo: l10n.assistantCardLoss,
          undone: l10n.assistantCardLost,
          failed: l10n.assistantCardUnlossFailed,
        ),
      ActionKind.taskBooking => (
          confirm: l10n.assistantBook,
          decline: l10n.assistantNotNowBook,
          done: l10n.assistantBooked,
          undo: l10n.assistantUndo,
          undone: l10n.taskBookingUndone,
          failed: l10n.assistantBookFailed,
        ),
      ActionKind.spaceBooking => (
          confirm: l10n.assistantBook,
          decline: l10n.assistantNotNowBook,
          done: l10n.assistantBooked,
          undo: l10n.assistantUndo,
          undone: l10n.assistantBookingUndone,
          failed: l10n.assistantBookFailed,
        ),
      ActionKind.taskCreate => (
          confirm: l10n.taskCreateConfirm,
          decline: l10n.taskCreateNotNow,
          done: l10n.taskCreated,
          undo: null,
          // 重开的旧对话里建过、后来删了的任务。
          undone: l10n.taskDeleted,
          failed: l10n.taskCreateFailed,
        ),
      ActionKind.taskUpdate => (
          confirm: l10n.taskUpdateConfirm,
          decline: l10n.taskUpdateNotNow,
          done: l10n.taskUpdated,
          undo: null,
          undone: l10n.taskDeleted,
          failed: l10n.taskUpdateFailed,
        ),
      ActionKind.taskCancel => (
          confirm: l10n.taskDelete,
          decline: l10n.taskKeep,
          done: l10n.taskDeleted,
          undo: null,
          undone: null,
          failed: l10n.taskDeleteFailed,
        ),
      ActionKind.applicationSubmit => (
          confirm: l10n.assistantSubmitApplication,
          decline: l10n.assistantNotNowSubmit,
          done: l10n.assistantSubmitted,
          undo: null,
          // 重开的旧对话里交过、后来撤回了的申请。
          undone: l10n.assistantRevoked,
          failed: l10n.assistantSubmitFailed,
        ),
      ActionKind.bookingCancel => (
          confirm: l10n.assistantCancelBooking,
          decline: l10n.assistantNotNowCancel,
          done: l10n.assistantBookingCancelled,
          undo: null,
          undone: null,
          failed: l10n.assistantCancelFailed,
        ),
      ActionKind.evaluationSubmit => (
          confirm: l10n.assistantEvaluationSubmit,
          decline: l10n.assistantEvaluationNotNow,
          done: l10n.assistantEvaluationSubmitted,
          undo: null,
          undone: null,
          failed: l10n.assistantEvaluationSubmitFailed,
        ),
      ActionKind.agendaAdd => _agendaLabels(l10n, l10n.assistantAgendaAdded),
      ActionKind.agendaUpdate => _agendaLabels(l10n, l10n.assistantAgendaUpdated),
      ActionKind.agendaComplete => _agendaLabels(l10n, l10n.assistantAgendaCompleted),
      ActionKind.agendaRemove => _agendaLabels(l10n, l10n.assistantAgendaRemoved),
      ActionKind.externalTool || ActionKind.appAction => (
          confirm: l10n.externalRun,
          decline: l10n.externalNotNow,
          done: l10n.externalDone,
          undo: null,
          undone: null,
          failed: l10n.externalFailed,
        ),
    };

/// 改待办与日程只在本机、直接生效，没有待确认的那一张；主键与次键用不上，照通用的写。
({String confirm, String decline, String done, String? undo, String? undone, String failed}) _agendaLabels(
        L10n l10n, String done) =>
    (
      confirm: l10n.externalRun,
      decline: l10n.externalNotNow,
      done: done,
      undo: l10n.assistantUndo,
      undone: l10n.assistantUndone,
      failed: l10n.externalFailed,
    );

/// 标题下的几行：各一行 `rowMeta`。
class _Lines extends StatelessWidget {
  const _Lines({required this.title, required this.lines, required this.faded});

  final String title;
  final List<String> lines;
  final bool faded;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, 0),
      child: FadedTint(
        faded: faded,
        builder: (context, tint) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: t.heading.copyWith(color: tint(c.textPrimary))),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(top: Gap.xs),
                child: Text(line, style: t.rowMeta.copyWith(color: tint(c.textSecondary))),
              ),
          ],
        ),
      ),
    );
  }
}

/// 待确认的一件事：标题行「待确认」，底部主键与「暂不……」，有始终允许时带勾选行。
/// 办成以后整张换成结果卡。
class PendingActionView extends ConsumerWidget {
  const PendingActionView(this.card, {super.key});

  final PendingActionCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = card.action;
    return ListenableBuilder(
      listenable: action,
      // 办成以后整张换成结果：原地淡换，高度滑过去。
      builder: (context, _) => RucSwitcher(resize: true, child: _content(context, ref)),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final action = card.action;
    final labels = actionLabels(l10n, action.kind);
    if (action.result case final ToolOutput output) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, inner) in output.cards.indexed) ...[
            if (i > 0) const SizedBox(height: Gap.m),
            ResultCard(card: inner),
          ],
        ],
      );
    }
    final declined = action.state == PendingActionState.declined;
    return RucCard(
      title: _actionCardTitle(l10n, action.kind),
      action: CardCorner(declined ? null : const _PendingTag()),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Lines(title: action.title, lines: action.lines, faded: declined),
          RucMaybe(
            child: action.confirm.scope != null && !declined
                ? _AlwaysAllow(pending: action.confirm, enabled: !action.busy)
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
            child: RucSwitcher(
              resize: true,
              alignment: Alignment.centerLeft,
              child: declined
                  ? Padding(
                      key: const ValueKey('declined'),
                      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                      child: _Status(text: l10n.assistantActionNotDone, positive: false),
                    )
                  : _ConfirmButtons(
                      key: const ValueKey('buttons'),
                      confirm: action.confirmLabel ?? labels.confirm,
                      decline: labels.decline,
                      busy: action.busy,
                      onConfirm: () async {
                        try {
                          await action.run();
                        } on Object catch (error) {
                          if (context.mounted) await _report(context, ref, error, title: labels.failed);
                        }
                      },
                      onDecline: action.decline,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 自动任务后台没办成、等用户按的一步：标题行「待确认」，底部「办理」与「暂不办理」。
/// 按了「办理」由 Remi 在任务对话里接着办，卡片收成一行状态。
class TaskConfirmView extends StatelessWidget {
  const TaskConfirmView(this.card, {super.key});

  final TaskConfirmCard card;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final confirm = card.confirm;
    return ListenableBuilder(
      listenable: confirm,
      builder: (context, _) {
        final state = confirm.state;
        return RucCard(
          title: confirm.inTask ? l10n.taskCardTitle : _confirmCardTitle(l10n, confirm.tool),
          action: CardCorner(switch (state) {
            TaskConfirmState.pending => const _PendingTag(),
            TaskConfirmState.expired => Padding(
                padding: const EdgeInsets.only(right: Gap.xl - Gap.s),
                child: Text(l10n.assistantExpired, style: context.type.rowMeta.copyWith(color: context.colors.textTertiary)),
              ),
            _ => null,
          }),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Lines(
                title: confirm.title,
                lines: confirm.lines,
                faded: state == TaskConfirmState.declined || state == TaskConfirmState.expired,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
                child: RucSwitcher(
                  resize: true,
                  alignment: Alignment.centerLeft,
                  child: switch (state) {
                    TaskConfirmState.pending => _ConfirmButtons(
                        key: const ValueKey('buttons'),
                        confirm: l10n.taskConfirmAct,
                        decline: l10n.taskConfirmDecline,
                        busy: false,
                        onConfirm: () => confirm.press(ConfirmScope.of(context)),
                        onDecline: confirm.decline,
                      ),
                    // 当时没按的：按钮还在、按不了，要办就重新问 Remi。
                    TaskConfirmState.expired => _ConfirmButtons(
                        key: const ValueKey('expired'),
                        confirm: l10n.taskConfirmAct,
                        decline: l10n.taskConfirmDecline,
                        busy: false,
                        onConfirm: null,
                        onDecline: null,
                      ),
                    TaskConfirmState.pressed => Padding(
                        key: const ValueKey('pressed'),
                        padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                        child: _Status(text: l10n.taskConfirmPressed, positive: true),
                      ),
                    TaskConfirmState.declined => Padding(
                        key: const ValueKey('declined'),
                        padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                        child: _Status(text: l10n.assistantActionNotDone, positive: false),
                      ),
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 重开的旧对话里一张待确认卡的标题：按放出它的工具写是哪一类事。
String _confirmCardTitle(L10n l10n, String tool) => switch (tool) {
      'space_book' || 'booking_cancel' => l10n.assistantCardBooking,
      'hall_fill' || 'hall_submit' => l10n.assistantCardApplication,
      'activity_join' => l10n.assistantCardActivity,
      'visitor_book' => l10n.assistantCardVisitor,
      'card_loss' => l10n.assistantCardCampusCard,
      'evaluation_fill' || 'evaluation_submit' => l10n.assistantCardEvaluation,
      'task_create' || 'task_update' || 'task_cancel' => l10n.taskCardTitle,
      final t when t.startsWith('app_') => l10n.assistantCardApp,
      // 剩下的是外部服务（MCP）的工具：名字带服务前缀，列不完。
      _ => l10n.externalToolsGroup,
    };

/// 卡片标题行写的是哪一类事。
String _actionCardTitle(L10n l10n, ActionKind kind) => switch (kind) {
      ActionKind.activityJoin => l10n.assistantCardActivity,
      ActionKind.visitorBook => l10n.assistantCardVisitor,
      ActionKind.cardLoss || ActionKind.cardUnloss => l10n.assistantCardCampusCard,
      ActionKind.evaluationSubmit => l10n.assistantCardEvaluation,
      ActionKind.taskCreate || ActionKind.taskUpdate || ActionKind.taskCancel => l10n.taskCardTitle,
      ActionKind.taskBooking || ActionKind.spaceBooking || ActionKind.bookingCancel => l10n.assistantCardBooking,
      ActionKind.applicationSubmit => l10n.assistantCardApplication,
      ActionKind.externalTool => l10n.externalToolsGroup,
      ActionKind.appAction => l10n.assistantCardApp,
      ActionKind.agendaAdd ||
      ActionKind.agendaUpdate ||
      ActionKind.agendaComplete ||
      ActionKind.agendaRemove =>
        l10n.assistantCardAgenda,
    };

/// 办成的一件事：标题、几行、状态；能撤回的，标题行右侧给撤回键（文字按钮），撤回后
/// 整张变灰、状态换成撤回后的说法。
class ActionResultView extends ConsumerWidget {
  const ActionResultView(this.card, {super.key});

  final ActionResultCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final result = card.result;
    final labels = actionLabels(l10n, result.kind);
    return ListenableBuilder(
      listenable: result,
      builder: (context, _) {
        final undone = result.state == ActionResultState.undone;
        return RucCard(
          title: _actionCardTitle(l10n, result.kind),
          action: CardCorner(switch (result.state) {
            ActionResultState.done when result.canUndo => RucTextButton(
                label: labels.undo!,
                onPressed: () async {
                  try {
                    await result.undoIt();
                  } on Object catch (error) {
                    if (context.mounted) await _report(context, ref, error, title: l10n.assistantUndoFailed);
                  }
                },
              ),
            ActionResultState.undoing => const Padding(
                padding: EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
                child: RucDelayedSpinner(size: 16),
              ),
            _ => null,
          }),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Lines(title: result.title, lines: result.lines, faded: undone),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.m, Gap.xl, Gap.s),
                child: RucSwitcher(
                  resize: true,
                  alignment: Alignment.centerLeft,
                  child: _Status(
                    key: ValueKey(undone),
                    text: undone ? labels.undone! : labels.done,
                    positive: !undone,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 代填的报修单：受理部门、表名、各栏与联系方式，缺的写在下面；底部「提交报修」。
/// 授权关转来的带「待确认」与「暂不提交」。提交接口还没在真实账号上走通过，标题旁标
/// 「测试中」。
class RepairFillView extends ConsumerWidget {
  const RepairFillView(this.card, {super.key});

  final RepairFillCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filling = card.filling;
    return ListenableBuilder(
      listenable: filling,
      // 后来又放了一张时，这张原地收成一句话。
      builder: (context, _) => RucSwitcher(resize: true, child: _content(context, ref)),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final filling = card.filling;
    if (card.version != filling.version) {
      return Text(l10n.assistantCardSuperseded, style: t.rowMeta.copyWith(color: c.textTertiary));
    }
    final submitted = filling.state == RepairFillState.submitted;
    final pending = filling.pending;
    final missing = [for (final f in filling.missing) f.label];
    Future<void> submit() async {
      try {
        await filling.submit();
      } on Object catch (error) {
        if (context.mounted) await _report(context, ref, error, title: l10n.assistantSubmitFailed);
      }
    }

    return RucCard(
      title: filling.form.department,
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CardCorner(pending != null && !submitted ? const _PendingTag() : null),
          AnimatedPadding(
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            padding: EdgeInsets.only(left: Gap.s, right: pending != null && !submitted ? Gap.l : Gap.xl - Gap.s),
            child: RucBadge(label: l10n.assistantTesting),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, Gap.s),
            child: Text(filling.form.name, style: t.heading),
          ),
          RucMaybe(
            child: pending != null && !submitted
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
                    child: Text(l10n.assistantSubmitAsYou, style: t.rowMeta.copyWith(color: c.textSecondary)),
                  )
                : null,
          ),
          for (final f in filling.fillable)
            RucFieldRow(label: f.label, value: filling.textOf(f) ?? '', placeholder: l10n.assistantNotFilled, wrap: true),
          for (final f in filling.photoFields)
            RucMaybe(
              child: !submitted || filling.photosOf(f).isNotEmpty
                  ? _RepairPhotos(filling: filling, field: f, locked: submitted || filling.busy)
                  : null,
            ),
          RucMaybe(
            child: missing.isNotEmpty && !submitted
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, 0),
                    child: Text(l10n.assistantStillMissing(missing.join(l10n.listSeparator)),
                        style: t.rowMeta.copyWith(color: c.textSecondary)),
                  )
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
            child: RucSwitcher(
              resize: true,
              alignment: Alignment.centerLeft,
              child: submitted
                  ? Padding(
                      key: const ValueKey('done'),
                      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                      child: _Status(text: l10n.assistantRepairSubmitted(filling.form.department), positive: true),
                    )
                  : pending == null
                  ? RucButton(
                      key: const ValueKey('button'),
                      label: l10n.assistantRepairSubmit,
                      primary: true,
                      busy: filling.busy,
                      onPressed: missing.isEmpty && !filling.busy ? submit : null,
                    )
                  : _ConfirmButtons(
                      key: const ValueKey('buttons'),
                      confirm: l10n.assistantRepairSubmit,
                      decline: l10n.assistantNotNowSubmit,
                      busy: filling.busy,
                      onConfirm: missing.isEmpty ? submit : null,
                      onDecline: filling.decline,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 报修单上的一栏照片：Remi 填的用户发来的照片，用户也能在这里添加、移除。
class _RepairPhotos extends StatelessWidget {
  const _RepairPhotos({required this.filling, required this.field, required this.locked});

  final RepairFilling filling;
  final RepairField field;

  /// 在提交或已提交。
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final photos = filling.photosOf(field);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(field.label, style: context.type.rowTitle),
          const SizedBox(width: Gap.l),
          Expanded(
            child: RepairPhotoGrid(
              alignment: WrapAlignment.end,
              photos: [for (final p in photos) p.path],
              onRemove: locked ? null : (i) => filling.removePhoto(field, photos[i]),
              onAdd: locked
                  ? null
                  : () async {
                      if (await pickRepairPhoto(context, field) case final picked?) {
                        filling.addPhoto(field, RepairPick(path: picked.path, name: picked.name));
                      }
                    },
            ),
          ),
        ],
      ),
    );
  }
}

/// 任务卡上的「修改」怎么办：改任务是在对话里说一句、由助手重建，所以由放着卡片的
/// 那段对话给（把输入框填上开头、交给用户接着说）。
class TaskEditScope extends InheritedWidget {
  const TaskEditScope({super.key, required this.onEdit, required super.child});

  final void Function(AgentTask task) onEdit;

  static void Function(AgentTask task) of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TaskEditScope>()?.onEdit ??
      (throw StateError('任务卡要放在对话页里：外面没有 TaskEditScope'));

  @override
  bool updateShouldNotify(TaskEditScope oldWidget) => onEdit != oldWidget.onEdit;
}

/// 已创建的任务：状态「已创建任务」、任务名，检查时间、执行、
/// 授权、结束四行，底部「修改」「取消任务」。
class TaskCardView extends ConsumerWidget {
  const TaskCardView(this.card, {super.key});

  final TaskCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final handle = card.handle;
    return ListenableBuilder(
      listenable: handle,
      builder: (context, _) {
        final task = handle.task;
        final deleted = handle.deleted;
        final rows = taskRows(l10n, task);
        return RucCard(
          title: l10n.taskCardTitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, 0),
                child: RucSwitcher(
                  child: Row(
                    key: ValueKey(deleted),
                    children: [
                      Icon(deleted ? Icons.remove_circle_outline_rounded : Icons.schedule_rounded,
                          size: 16, color: deleted ? c.textTertiary : c.positive),
                      const SizedBox(width: Gap.xs + 2),
                      Text(deleted ? l10n.taskDeleted : card.updated ? l10n.taskUpdated : l10n.taskCreated,
                          style: t.rowMeta.copyWith(color: deleted ? c.textTertiary : c.positive)),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, Gap.xs),
                child: FadedTint(
                  faded: deleted,
                  builder: (context, tint) => Text(task.name, style: t.heading.copyWith(color: tint(c.textPrimary))),
                ),
              ),
              for (final (i, r) in rows.indexed)
                Container(
                  decoration: BoxDecoration(
                    border: i == 0 ? null : Border(top: BorderSide(color: c.border, width: 0.5)),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: Gap.xl, vertical: Gap.s + 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 76, child: Text(r.label, style: t.body.copyWith(color: c.textSecondary))),
                      const SizedBox(width: Gap.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(r.value, style: t.body.copyWith(fontWeight: FontWeight.w500)),
                            if (r.note case final String note when note.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(note, style: t.rowMeta.copyWith(color: c.textSecondary)),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              RucMaybe(
                child: deleted
                    ? null
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (task.exact) const BackgroundNotice(padding: EdgeInsets.fromLTRB(Gap.m, Gap.s, Gap.m, 0)),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
                            child: Row(
                              children: [
                                Expanded(child: RucButton(label: l10n.taskEdit, muted: true, onPressed: () => TaskEditScope.of(context)(task))),
                                const SizedBox(width: Gap.s),
                                Expanded(
                                  child: RucButton(
                                    label: l10n.taskDelete,
                                    muted: true,
                                    danger: true,
                                    busy: handle.busy,
                                    onPressed: handle.busy
                                        ? null
                                        : () async {
                                            if (!await confirmTaskCancel(context, task)) return;
                                            try {
                                              await handle.delete();
                                            } on Object catch (error) {
                                              if (context.mounted) await _report(context, ref, error, title: l10n.taskDeleteFailed);
                                            }
                                          },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 任务卡与「时间与要求」共用的几行：时间、结束、要求（只提醒的是提醒的话）、办理。
List<({String label, String value, String? note})> taskRows(L10n l10n, AgentTask task) {
  final classes = task.wakes.any((w) => w is ClassWake);
  final acts = switch (task.acts) {
    TaskActs.notify => (value: l10n.taskActsNotify, note: null as String?),
    TaskActs.reversible => (value: l10n.taskActsReversible, note: l10n.taskActsReversibleNote as String?),
    TaskActs.irreversible => (value: l10n.taskActsIrreversible, note: l10n.taskActsIrreversibleNote as String?),
  };
  return [
    (label: l10n.taskWakeLabel, value: task.exact ? l10n.taskOnTime(wakesText(l10n, task.wakes)) : wakesText(l10n, task.wakes), note: classes ? l10n.taskClassNote : null),
    (label: l10n.taskEndLabel, value: endText(l10n, task), note: task.untilSemesterEnd ? l10n.taskSemesterEnd : null),
    if (task.reminder case final String r)
      (label: l10n.taskReminderLabel, value: r, note: null)
    else
      (label: l10n.taskInstructionLabel, value: [for (final w in task.instruction) w.text].join('\n'), note: null),
    if (!task.isReminder) (label: l10n.taskActsLabel, value: acts.value, note: acts.note),
  ];
}

/// 「某日 HH:MM」，今天只写钟点用不着：任务卡上的时刻都在以后，写全。
String _dayClock(L10n l10n, DateTime d) => '${l10n.taskDay(d)} ${clockText(Duration(hours: d.hour, minutes: d.minute))}';

/// 结束那一行：定了时刻写时刻，没定写「办完后由 Remi 结束」。
String endText(L10n l10n, AgentTask task) => switch (task.until) {
      final DateTime u => _dayClock(l10n, u),
      null => l10n.taskEndAuto,
    };

/// 唤醒时机，几条用「；」接起来。固定钟点按星期归组：「每周二、周三 08:00、20:00」。
String wakesText(L10n l10n, List<TaskWake> wakes) {
  final parts = <String>[];
  final groups = <String, List<AtWake>>{};
  for (final w in wakes) {
    if (w is AtWake && w.date == null) (groups[w.weekdays.join(',')] ??= []).add(w);
  }
  final grouped = <String>{};
  for (final w in wakes) {
    switch (w) {
      case AtWake(date: final DateTime d):
        parts.add(_dayClock(l10n, d.add(w.at)));
      case AtWake(:final weekdays):
        final key = weekdays.join(',');
        if (!grouped.add(key)) continue;
        final times = [for (final g in groups[key]!..sort((a, b) => a.at.compareTo(b.at))) clockText(g.at)].join('、');
        parts.add(weekdays.isEmpty || weekdays.length == 7
            ? l10n.taskDaily(times)
            : l10n.taskWeekly([for (final d in [...weekdays]..sort()) weekdayLabel(l10n, d)].join('、'), times));
      case EveryWake(:final hours, from: final Duration f, to: final Duration t):
        parts.add(l10n.taskEveryHoursBetween(hours, clockText(f), clockText(t)));
      case EveryWake(:final hours):
        parts.add(l10n.taskEveryHours(hours));
      case ClassWake(:final trigger):
        parts.add(classTriggerText(l10n, trigger));
      case EventWake(:final event):
        parts.add(switch (event) {
          'notice' => l10n.taskOnNotice,
          'grade' => l10n.taskOnGrade,
          'booking' => l10n.taskOnBooking,
          'application' => l10n.taskOnApplication,
          'repair' => l10n.taskOnRepair,
          _ => l10n.taskOnCardTrade,
        });
    }
  }
  return parts.join(l10n.taskReasonSeparator);
}

/// 「每节课上课前 10 分钟」「每周三第一节课上课前」「「数据结构」下课后」。
String classTriggerText(L10n l10n, ClassTrigger t) {
  final base = switch ((t.course, t.first)) {
    (null, false) => l10n.taskClassEvery,
    (null, true) => l10n.taskClassFirst,
    (final String c, false) => l10n.taskClassCourse(c),
    (final String c, true) => l10n.taskClassFirstCourse(c),
  };
  final which = switch (t.weekday) {
    final int w when t.course == null && !t.first => l10n.taskClassOnDay(weekdayLabel(l10n, w)),
    final int w => l10n.taskClassWeekly(weekdayLabel(l10n, w), base),
    null when t.first => l10n.taskClassDaily(base),
    null => base,
  };
  return t.after ? l10n.taskClassAfter(which, t.minutes) : l10n.taskClassBefore(which, t.minutes);
}

/// 「周一」……「周日」。
String weekdayLabel(L10n l10n, int weekday) => l10n.taskWeekday(DateTime(2024, 1, weekday));

/// 一个事项的须知与本人声明：逐条列出（点开看正文），底部「确认」。确认后收成一行状态。
class DeclarationView extends ConsumerWidget {
  const DeclarationView(this.card, {super.key});

  final DeclarationCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final declaration = card.declaration;
    final filling = declaration.filling;
    return ListenableBuilder(
      listenable: Listenable.merge([declaration, filling]),
      builder: (context, _) {
        // 用户在申请卡上直接按了「提交申请」也算确认了这一份。
        final done = declaration.state == DeclarationState.confirmed ||
            (filling.declared && filling.declarationDigest == declaration.record.digest);
        return RucCard(
          title: declaration.filling.matter.name,
          action: CardCorner(done ? null : const _PendingTag()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, 0),
                child: Text(l10n.assistantDeclarationTitle(declaration.items.length), style: t.heading),
              ),
              _Confirmations(items: declaration.items, heading: null),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
                child: RucSwitcher(
                  resize: true,
                  alignment: Alignment.centerLeft,
                  child: done
                      ? Padding(
                          key: const ValueKey('done'),
                          padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                          child: _Status(text: l10n.assistantDeclared, positive: true),
                        )
                      : RucButton(
                          key: const ValueKey('button'),
                          label: l10n.assistantDeclare,
                          primary: true,
                          busy: declaration.busy,
                          onPressed: declaration.busy
                              ? null
                              : () async {
                                  try {
                                    await declaration.confirm();
                                  } on Object catch (error) {
                                    if (context.mounted) await _report(context, ref, error, title: l10n.assistantDeclareFailed);
                                  }
                                },
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 改用途：底部面板里一排 chip，点了就关、就改。学校系统改不了已有预约的用途，改是
/// 撤销后按新用途重约同一段，面板底部写明这一点。
Future<void> _pickPurpose(BuildContext context, WidgetRef ref, SpaceBooking booking, PurposeChoice purpose) async {
  final l10n = L10n.of(context);
  final picked = await showRucSheet<UseType>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: l10n.assistantPurpose,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
          child: Wrap(
            spacing: Gap.s,
            runSpacing: Gap.s,
            children: [
              for (final u in purpose.options)
                RucChip(
                  label: u.name,
                  selected: u.id == purpose.current.id,
                  onPressed: () => Navigator.of(sheet).pop(u),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.xl, Gap.s),
          child: Text(
            l10n.assistantPurposeNote,
            style: sheet.type.rowMeta.copyWith(color: sheet.colors.textTertiary),
          ),
        ),
      ],
    ),
  );
  if (picked == null || picked.id == purpose.current.id || !context.mounted) return;
  try {
    await booking.changePurpose(picked);
  } on Object catch (error) {
    if (!context.mounted) return;
    final shown = error is RebookFailed ? error.cause : error;
    await _report(context, ref, shown, title: error is RebookFailed ? l10n.assistantRebookFailed : l10n.assistantPurposeFailed);
  }
}

/// 用户原有的一条预约，等他按「取消预约」。按下即取消，不再弹确认框：这张卡片就是
/// 确认（规范「浮层」一节的助手例外）。
class CancelBookingView extends ConsumerWidget {
  const CancelBookingView(this.card, {super.key});

  final CancelBookingCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final cancellation = card.cancellation;
    return ListenableBuilder(
      listenable: cancellation,
      builder: (context, _) {
        final done = cancellation.state == CancellationState.cancelled;
        final declined = cancellation.state == CancellationState.declined;
        final waiting = !done && !declined;
        Future<void> cancel() async {
          try {
            await cancellation.cancel();
          } on Object catch (error) {
            if (context.mounted) await _report(context, ref, error, title: l10n.assistantCancelFailed);
          }
        }

        return RucCard(
          title: _dayLabel(l10n, cancellation.slot) ?? l10n.assistantCardBooking,
          action: CardCorner(waiting ? const _PendingTag() : null),
          child: _SlotBody(
            slot: cancellation.slot,
            place: cancellation.place,
            periodText: cancellation.periodText,
            faded: done,
            bottom: RucSwitcher(
              resize: true,
              alignment: Alignment.centerLeft,
              child: done
                  ? _Status(key: const ValueKey('done'), text: l10n.assistantBookingCancelled, positive: false)
                  : declined
                  ? _Status(key: const ValueKey('kept'), text: l10n.assistantBookingKept, positive: true)
                  : cancellation.pending == null
                  ? RucButton(
                      key: const ValueKey('button'),
                      label: l10n.assistantCancelBooking,
                      primary: true,
                      busy: cancellation.busy,
                      onPressed: cancellation.busy ? null : cancel,
                    )
                  : _ConfirmButtons(
                      key: const ValueKey('buttons'),
                      confirm: l10n.assistantCancelBooking,
                      decline: l10n.assistantNotNowCancel,
                      busy: cancellation.busy,
                      onConfirm: cancel,
                      onDecline: cancellation.decline,
                    ),
            ),
          ),
        );
      },
    );
  }
}

/// 代填的申请：部门、事项名、各栏，缺的可点了补；底部「提交申请」。
class HallFillView extends ConsumerStatefulWidget {
  const HallFillView(this.card, {super.key});

  final HallFillCard card;

  @override
  ConsumerState<HallFillView> createState() => _HallFillViewState();
}

class _HallFillViewState extends ConsumerState<HallFillView> {
  /// 提交前检查出的问题，写在按钮上方。
  List<String> _problems = const [];

  HallFilling get _filling => widget.card.filling;

  /// 打开全表（[_HallFormSheet]）。卡片上任一行都开它：卡片只是摘要。
  Future<void> _openForm() async {
    final submitted = _filling.state.index >= HallFillState.submitted.index;
    await showRucSheet<void>(
      context: context,
      builder: (_) => _HallFormSheet(filling: _filling, locked: submitted),
    );
    if (!mounted) return;
    setState(() => _problems = const []);
    // 规则给的提示（「请先关注公众号」这类）与填写页一样以提示条给出。
    final notes = _filling.takeNotes();
    if (notes.isNotEmpty) ScaffoldMessenger.of(context).showRucSnackBar(notes.join('\n'), replace: true);
  }

  Future<void> _submit() async {
    final l10n = L10n.of(context);
    // 须知与本人声明的原文都列在卡片上（见 [_Confirmations]），按「提交申请」即确认：
    // 选上声明，再查一遍。
    await _filling.confirmAll();
    if (!mounted) return;
    final problems = await _filling.problems(
      missing: l10n.hallRequiredMissing,
      missingInRow: l10n.hallRequiredMissingInRow,
      tooShort: l10n.hallTooShort,
      tooLong: l10n.hallTooLong,
    );
    if (!mounted) return;
    final blocking = [for (final p in problems) if (p.blocking && p.message.isNotEmpty) p.message];
    setState(() => _problems = blocking);
    if (blocking.isNotEmpty) {
      unawaited(HapticFeedback.lightImpact());
      return;
    }
    // 只提醒、不拦的问题不再另弹确认框：助手提交前已经补过或问过用户，用户在卡片上
    // 按下就是照现状提交。
    try {
      await _filling.submit();
    } on Object catch (error) {
      if (mounted) await _report(context, ref, error, title: l10n.assistantSubmitFailed);
    }
  }

  Future<void> _revoke() async {
    final l10n = L10n.of(context);
    final go = await showRucConfirm(
      context,
      title: l10n.assistantRevokeTitle,
      body: l10n.assistantRevokeBody,
      confirm: l10n.assistantRevoke,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!go || !mounted) return;
    try {
      await _filling.revoke();
    } on Object catch (error) {
      if (mounted) await _report(context, ref, error, title: l10n.assistantRevokeFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filling = _filling;
    return ListenableBuilder(
      listenable: filling,
      // 后来又放了一张时，这张原地收成一句话。
      builder: (context, _) => RucSwitcher(resize: true, child: _content(context)),
    );
  }

  Widget _content(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final filling = _filling;
    // 同一份申请后来又放了一张卡：这张让位，免得两张各有一个提交按钮。
    if (widget.card.version != filling.version) {
      return Text(l10n.assistantCardSuperseded, style: t.rowMeta.copyWith(color: c.textTertiary));
    }
    // 已提交（含撤回中、已撤回）：各栏只读。
    final submitted = filling.state.index >= HallFillState.submitted.index;
    final facts = _facts(filling);
    final inputs = _inputs(filling);
    final gaps = _gaps(l10n, filling);
    final web = filling.needsWeb && !submitted;
    final confirms = filling.declarationItems;
    final pending = filling.pending;
    final revoked = filling.state == HallFillState.revoked;
    final departments = filling.matter.departments.join('、');
    final all = _systemFields(filling).length +
        inputs.length +
        filling.tables.length +
        [for (final a in filling.attachments) if (a.table == null) a].length;
    return RucCard(
      title: l10n.assistantCardApplication,
      // 代填后提交还没用真实账号走通过：标题旁标「测试中」。卡片标题行右边距按文字按钮留的，角标补齐到正文边距。
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CardCorner(pending != null && !submitted ? const _PendingTag() : null),
          AnimatedPadding(
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            padding: EdgeInsets.only(left: Gap.s, right: pending != null && !submitted ? Gap.l : Gap.xl - Gap.s),
            child: RucBadge(label: l10n.assistantTesting),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, Gap.s),
            child: Text(filling.matter.name, style: t.heading),
          ),
          // 还没提交：写明以用户的名义交给哪个部门。
          RucMaybe(
            child: submitted
                ? null
                : Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
                    child: Text(
                      departments.isEmpty ? l10n.assistantSubmitAsYou : l10n.assistantSubmitTo(departments),
                      style: t.rowMeta.copyWith(color: c.textSecondary),
                    ),
                  ),
          ),
          if (filling.stepped)
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
              child: Text(
                l10n.assistantStepOf(filling.launch.step + 1, filling.launch.stepNames.length, filling.stepName!),
                style: t.rowMeta.copyWith(color: c.textTertiary),
              ),
            ),
          // 前面交过的几步选了什么：用户据此决定要不要让助手退回重选。
          for (final s in filling.previous)
            RucFieldRow(label: s.name, value: [for (final c in s.choices) c.value].join(l10n.listSeparator), wrap: true),
          if (filling.previous.isEmpty)
            for (final name in filling.launch.stepNames.take(filling.launch.step))
              RucFieldRow(label: name, value: l10n.assistantStepDoneEarlier, wrap: true),
          // 摘要：系统带出的事实（空间、时段），主要两栏，各张重复表。点任一行进全表。
          for (final f in facts) RucFieldRow(label: f.label, value: filling.textOf(f)!, wrap: true),
          for (final f in inputs.take(2))
            RucFieldRow(
              label: f.label,
              value: filling.textOf(f) ?? '',
              placeholder: l10n.assistantNotFilled,
              // 提交前要能逐字核对，长的换行显示全。
              wrap: true,
              onTap: _openForm,
            ),
          for (final table in filling.tables)
            if (table.editable || filling.rowsOf(table).isNotEmpty)
              _TableSummary(filling: filling, table: table, onTap: _openForm),
          RucMaybe(
            child: gaps.isNotEmpty && !submitted
                ? _SummaryRow(
                    label: l10n.assistantToFill,
                    onTap: _openForm,
                    child: Text(
                      gaps.join(l10n.listSeparator),
                      key: ValueKey(gaps.join()),
                      textAlign: TextAlign.end,
                      style: t.rowTitle.copyWith(color: c.brand),
                    ),
                  )
                : null,
          ),
          if (confirms.isNotEmpty && (!submitted || filling.declared))
            _Confirmations(
              items: confirms,
              heading: submitted || filling.declared
                  ? l10n.assistantNoticesConfirmed(confirms.length)
                  : l10n.assistantNoticesOnSubmit(confirms.length),
              collapsed: true,
            ),
          if (all > 0)
            Center(child: RucTextButton(label: l10n.assistantViewAll(all), onPressed: _openForm)),
          RucMaybe(
            child: web
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
                    child: _WebExit(filling: filling),
                  )
                : null,
          ),
          RucMaybe(
            child: pending?.scope != null && !submitted ? _AlwaysAllow(pending: pending!, enabled: !filling.busy) : null,
          ),
          RucMaybe(
            child: _problems.isNotEmpty && !submitted
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, 0),
                    child: Text(_problems.join('\n'), style: t.rowMeta.copyWith(color: c.brand)),
                  )
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
            child: RucSwitcher(
              resize: true,
              alignment: Alignment.centerLeft,
              child: !filling.lastStep && !submitted
                  ? const SizedBox(key: ValueKey('step'), width: double.infinity)
                  : revoked
                  ? Padding(
                      key: const ValueKey('revoked'),
                      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                      child: _Status(text: l10n.assistantRevoked, positive: false),
                    )
                  : submitted || filling.state == HallFillState.revoking
                  ? Row(
                      key: const ValueKey('done'),
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                            child: _Status(
                              text: departments.isEmpty
                                  ? l10n.assistantSubmitted
                                  : l10n.assistantSubmittedReviewer(departments),
                              positive: true,
                            ),
                          ),
                        ),
                        CardCorner(
                          filling.canRevoke
                              ? RucTextButton(label: l10n.assistantRevoke, onPressed: _revoke)
                              : filling.state == HallFillState.revoking
                              ? const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
                                  child: RucDelayedSpinner(size: 16),
                                )
                              : null,
                        ),
                      ],
                    )
                  : pending == null
                  ? RucButton(
                      key: const ValueKey('button'),
                      label: l10n.assistantSubmitApplication,
                      primary: true,
                      busy: filling.busy,
                      onPressed: gaps.isEmpty && !web && !filling.busy ? _submit : null,
                    )
                  : _ConfirmButtons(
                      key: const ValueKey('buttons'),
                      confirm: l10n.assistantSubmitApplication,
                      decline: l10n.assistantNotNowSubmit,
                      busy: filling.busy,
                      onConfirm: gaps.isEmpty && !web ? _submit : null,
                      onDecline: filling.decline,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一个文件位：标题、格式与大小要求、已选的文件（可移除），右上「选择文件」。
/// 选文件只记在 [HallFilling] 里，按「提交申请」时才上传。
class _AttachmentSlot extends StatelessWidget {
  const _AttachmentSlot({
    required this.filling,
    required this.slot,
    required this.title,
    required this.locked,
  });

  final HallFilling filling;
  final HallFillAttachment slot;
  final String title;

  /// 在提交或已提交：不能再选、再删。
  final bool locked;

  Future<void> _pick(BuildContext context) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final limits = slot.limits;
    final file = await FilePicker.pickFile(
      type: limits.extensions.isEmpty ? FileType.any : FileType.custom,
      allowedExtensions: limits.extensions.isEmpty ? null : limits.extensions,
    );
    final path = file?.path;
    if (file == null || path == null) return;
    final size = file.lengthSync() ?? await file.length();
    try {
      filling.pick(slot, HallPickedFile(path: path, name: file.name, size: size));
    } on AttachmentRefusal catch (refusal) {
      messenger.showRucSnackBar(switch (refusal) {
        AttachmentTooMany(:final max) => l10n.hallFileTooMany(max),
        AttachmentWrongType(:final extension) => l10n.hallFileType(extension),
        AttachmentTooLarge(:final megabytes) => l10n.hallFileTooLarge(megabytes),
      });
    }
  }

  /// 「图片、Word、PDF」这样的格式说法：扩展名按种类并起来，按首次出现的先后。
  static String _formats(L10n l10n, List<String> extensions) {
    final kinds = <String>{
      for (final e in extensions)
        switch (e) {
          'jpg' || 'jpeg' || 'png' || 'gif' || 'bmp' => l10n.assistantFileKindImage,
          'doc' || 'docx' => 'Word',
          'xls' || 'xlsx' => 'Excel',
          'ppt' || 'pptx' => 'PPT',
          'zip' || 'rar' || '7z' => l10n.assistantFileKindArchive,
          _ => e.toUpperCase(),
        },
    };
    return kinds.join(l10n.listSeparator);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final limits = slot.limits;
    final files = filling.filesOf(slot);
    final full = limits.maxCount > 0 && files.length >= limits.maxCount;
    final rule = [
      if (limits.extensions.isNotEmpty) _formats(l10n, limits.extensions),
      if (limits.maxMegabytes > 0) l10n.assistantFileMaxSize(limits.maxMegabytes),
      if (limits.maxCount > 0) l10n.assistantFileMaxCount(limits.maxCount),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.rowTitle),
                    const SizedBox(height: Gap.xs),
                    Text(rule, style: t.rowMeta.copyWith(color: c.textTertiary)),
                  ],
                ),
              ),
              CardCorner(
                locked || full
                    ? null
                    : RucTextButton(
                        key: ValueKey(files.isEmpty),
                        label: files.isEmpty ? l10n.assistantPickFile : l10n.assistantPickAnother,
                        onPressed: () => _pick(context),
                      ),
              ),
            ],
          ),
          RucColumnChanges(
            children: [
              for (final f in files)
                Padding(
                  key: ObjectKey(f),
                  padding: const EdgeInsets.only(top: Gap.xs),
                  child: Row(
                    children: [
                      Icon(Icons.description_outlined, size: 18, color: c.textTertiary),
                      const SizedBox(width: Gap.s),
                      Expanded(
                        child: Text(f.name, style: t.body.copyWith(color: c.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      if (!locked)
                        IconButton(
                          tooltip: l10n.hallFileRemove,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.close_rounded, size: 18, color: c.textTertiary),
                          onPressed: () => filling.unpick(slot, f),
                        )
                      else
                        const SizedBox(height: 40),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 提交即确认的几条：办理须知与本人声明（「本人承诺」这类只有一个选项的栏）。
/// 每条一行标题，点开看原文。学校要本人知情确认，用户又不必一条条点：按「提交
/// 申请」就是确认，卡片上没列出原文的不会替用户选。
class _Confirmations extends StatefulWidget {
  const _Confirmations({required this.items, required this.heading, this.collapsed = false});

  final List<({String title, String content})> items;

  /// 列表上方那一句；为空不写（卡片自己的标题已经说了）。
  final String? heading;

  /// 先收成 [heading] 一行，点了才列出各条（申请卡：须知不挡着核对各栏）。
  final bool collapsed;

  @override
  State<_Confirmations> createState() => _ConfirmationsState();
}

class _ConfirmationsState extends State<_Confirmations> {
  final _open = <int>{};
  late bool _listed = !widget.collapsed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
      child: Material(
        color: c.surfaceMuted,
        shape: rucShape(Radii.concentric(Radii.card, Gap.l)),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.heading case final String heading)
                InkWell(
                  onTap: widget.collapsed ? () => setState(() => _listed = !_listed) : null,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, Gap.xs),
                    child: Text.rich(
                      TextSpan(text: heading, children: [
                        if (widget.collapsed)
                          TextSpan(
                            text: '  ${_listed ? L10n.of(context).actionCollapse : L10n.of(context).actionExpand}',
                            style: TextStyle(color: c.textTertiary),
                          ),
                      ]),
                      style: t.label,
                    ),
                  ),
                ),
              RucExpand(
                open: _listed,
                builder: (context) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_items(context)],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _items(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
          for (final (i, item) in widget.items.indexed) ...[
            InkWell(
              onTap: item.content.isEmpty ? null : () => setState(() => _open.contains(i) ? _open.remove(i) : _open.add(i)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(item.title, style: t.rowTitle)),
                    if (item.content.isNotEmpty)
                      AnimatedRotation(
                        turns: _open.contains(i) ? 0.5 : 0,
                        duration: Motion.of(context, Motion.enter),
                        curve: Motion.enterCurve,
                        child: Icon(Icons.expand_more_rounded, size: 18, color: c.textTertiary),
                      ),
                  ],
                ),
              ),
            ),
            RucExpand(
              open: _open.contains(i),
              builder: (context) => Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
                child: Text(item.content, style: t.rowMeta.copyWith(color: c.textSecondary)),
              ),
            ),
          ],
      ],
    );
  }
}

/// 补填一栏：标题是栏目名；有选项给一排选项，其余一个输入框（日期用日期选择器，
/// 人员按姓名搜，搜到几位给几位候选）。只能选一项的点了就填上、关掉；其余按「完成」，必填的
/// 有值才能按，选填的空着是清空。
class _FillSheet extends StatefulWidget {
  const _FillSheet({required this.filling, required this.field});

  final HallFilling filling;
  final HallFillField field;

  @override
  State<_FillSheet> createState() => _FillSheetState();
}

class _FillSheetState extends State<_FillSheet> {
  /// 打开时这一栏的样子：按「完成」时没改过就不算用户填的（只是点开看了看）。
  late final String? _before;

  @override
  void initState() {
    super.initState();
    _before = widget.filling.textOf(widget.field);
  }

  void _markIfChanged() {
    if (widget.filling.textOf(widget.field) != _before) widget.filling.markFieldByUser(widget.field);
  }

  late final _input = TextEditingController(text: _initialText);

  /// 选项栏选中的名字。
  late final Set<String> _picked = {
    for (final o in widget.filling.optionsOf(widget.field))
      if ((widget.filling.textOf(widget.field) ?? '').split('、').contains(o.name)) o.name,
  };

  /// 日期栏选中的值（与草稿里同样的写法）。
  Object? _date;

  /// 人员栏按名字搜出的几位。
  List<Map<String, dynamic>> _people = const [];

  bool _busy = false;
  String? _error;

  HallFormField get _f => widget.field.field;

  bool get _choice => _f.kind == FieldKind.radio || _f.kind == FieldKind.select || _f.kind == FieldKind.checkbox;
  bool get _many => _f.kind == FieldKind.checkbox || _f.multiple;

  String get _initialText => switch (_f.kind) {
        FieldKind.text || FieldKind.multiline || FieldKind.number || FieldKind.user =>
          widget.filling.textOf(widget.field) ?? '',
        _ => '',
      };

  bool get _clearable => HallFilling.clearable(widget.field);

  /// 点一下就定下来的单选，不用再按「完成」。
  bool get _instant => _choice && !_many;

  bool get _ready => _clearable || _filled;

  bool get _filled => switch (_f.kind) {
        FieldKind.radio || FieldKind.select || FieldKind.checkbox => _picked.isNotEmpty,
        FieldKind.date => _date != null,
        _ => _input.text.trim().isNotEmpty,
      };

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Object? value = switch (_f.kind) {
        FieldKind.radio || FieldKind.select || FieldKind.checkbox => [..._picked],
        FieldKind.date => null,
        _ => _input.text.trim(),
      };
      if (!_filled) {
        await widget.filling.clear(widget.field);
      } else if (_f.kind == FieldKind.date) {
        await widget.filling.setRaw(widget.field, _date);
      } else {
        await widget.filling.fill(widget.field, value);
      }
      _markIfChanged();
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      // 填上以后规则显示出 App 认不出的控件：值已经写进去了，关掉这一层，全表上给
      // 转网页的入口。
      if (error is ToolUnavailable) {
        _markIfChanged();
        Navigator.of(context).pop(false);
        return;
      }
      // 人员搜出不止一位：把候选列出来点选。
      if (_f.kind == FieldKind.person) {
        final rows = await widget.filling.searchPeople(widget.field, _input.text.trim());
        if (!mounted) return;
        setState(() {
          _busy = false;
          _people = rows;
          _error = rows.isEmpty ? L10n.of(context).assistantPersonNotFound : null;
        });
        return;
      }
      final l10n = L10n.of(context);
      setState(() {
        _busy = false;
        _error = l10n.assistantFillFailed(error is ToolArgumentError ? error.message : errorReason(l10n, error));
      });
    }
  }

  void _pickOption(String name) {
    if (_busy) return;
    final on = _picked.contains(name);
    // 点的就是现在这一项，又清不掉：等于没改。
    if (_instant && on && !_clearable) return Navigator.of(context).pop(true);
    setState(() {
      if (!_many) _picked.clear();
      on ? _picked.remove(name) : _picked.add(name);
    });
    if (_instant) unawaited(_done());
  }

  Future<void> _pickPerson(Map<String, dynamic> row) async {
    setState(() => _busy = true);
    await widget.filling.setRaw(widget.field, personValue(_f.person!, row));
    _markIfChanged();
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final options = widget.filling.optionsOf(widget.field);
    return RucSheetFrame(
      title: widget.field.label,
      action: _instant
          ? null
          : ListenableBuilder(
              listenable: _input,
              builder: (context, _) => RucButton(
                label: l10n.actionDone,
                primary: true,
                busy: _busy,
                onPressed: _ready && !_busy ? _done : null,
              ),
            ),
      children: [
        if (_choice)
          // 选项成块（规范「底部面板」）：白色胶囊放在浅灰块上才看得出来。
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(Gap.m),
            decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final o in options)
                  RucChip(
                    label: o.name,
                    selected: _picked.contains(o.name),
                    onPressed: () => _pickOption(o.name),
                  ),
              ],
            ),
          )
        else if (_f.kind == FieldKind.date)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
            decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
            child: HallDateEditor(
              field: _f,
              value: _date ?? widget.filling.valueOf(widget.field),
              onChanged: (v) => setState(() => _date = v),
            ),
          )
        else ...[
          RucTextField(
            controller: _input,
            autofocus: true,
            minLines: 1,
            maxLines: _f.kind == FieldKind.multiline ? 6 : 1,
            keyboardType: _f.kind == FieldKind.number
                ? const TextInputType.numberWithOptions(decimal: true)
                : (_f.phone || _f.userType == 'mobile')
                    ? TextInputType.phone
                    : TextInputType.text,
            style: t.rowTitle,
            hint: _f.kind == FieldKind.person ? l10n.assistantPersonHint : (_f.placeholder ?? l10n.hallInput),
            radius: Radii.concentric(Radii.sheet, Gap.m),
            minHeight: 52,
          ),
          RucMaybe(
            child: _people.isEmpty
                ? null
                : Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: Gap.m),
                    padding: const EdgeInsets.all(Gap.m),
                    decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
                    child: Wrap(
                      spacing: Gap.s,
                      runSpacing: Gap.s,
                      children: [
                        for (final row in _people.take(12))
                          RucChip(
                            label: [row['name'], row['college'] ?? row['number']]
                                .where((v) => '${v ?? ''}'.trim().isNotEmpty)
                                .join(' · '),
                            selected: false,
                            onPressed: () => _pickPerson(row),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
        RucMaybe(
          child: switch (_error) {
            final String error => Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.s, 0),
                child: Text(error, style: t.rowMeta.copyWith(color: c.brand)),
              ),
            null => null,
          },
        ),
      ],
    );
  }
}

/// 重复表的一行在卡片上的样子：认得出是哪一行的那一格（如课程名称），加上可写
/// 各列的取值，如「高等数学（三） · 已勾选」。行号、编号一类的系统列，以及只读的
/// 其余各列（周次、地点、工号）不列：卡片是给人核对填了什么的。
String _rowLine(L10n l10n, HallFilling filling, FormRepeat repeat, Map<String, Object?> row) {
  final columns = repeat.columns;
  bool writable(HallFormField c) => c.access == FieldAccess.editable || c.access == FieldAccess.required;
  bool coded(HallFormField c) => c.key == repeat.numberColumn || RegExp(r'(号|序号|编号)$').hasMatch(c.label ?? '');
  final name = columns
      .where((c) => !writable(c) && !coded(c) && c.kind == FieldKind.text)
      .map((c) => filling.cellText(c, row))
      .whereType<String>()
      .firstOrNull;
  final states = [
    for (final c in columns)
      if (writable(c) && !coded(c))
        if (HallFilling.isTick(c))
          filling.cellText(c, row) == null ? l10n.assistantNotTicked : l10n.assistantTicked
        else if (filling.cellText(c, row) case final String text)
          text,
  ];
  return [?name, ...states].join(' · ');
}

/// 任务办出的卡片外面套的：按「办理」交给办它的 Agent，见 [TaskConfirm.press]。
class ConfirmScope extends InheritedWidget {
  const ConfirmScope({super.key, required this.onPress, required super.child});

  final void Function(TaskConfirm confirm) onPress;

  static void Function(TaskConfirm) of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ConfirmScope>()!.onPress;

  @override
  bool updateShouldNotify(ConfirmScope old) => false;
}
