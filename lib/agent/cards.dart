/// 工具放出的结果卡。一种卡的事都写在它自己的类里：能按的是什么、怎么记进对话记录与任务记录、还等不等
/// 用户按；画法在 `ui/assistant/result_cards.dart` 的 `ResultCard` 里接一行，漏了编译不过。
///
/// 多数工具用不着新的一种：要用户确认的放 [PendingActionCard]，办成了的放 [ActionResultCard]，标题、几行
/// 说明和按钮由工具给。只有画法不一样的才单独写一种。
library;

import 'actions.dart';
import 'authorization.dart' show PendingConfirm;
import 'agents.dart';
import 'hall_filling.dart';
import 'mail_draft.dart';
import 'repair_filling.dart';
import 'tasks/task_application.dart';
import 'tasks/task_log.dart';
import 'tools/format.dart';

sealed class AssistantCard {
  const AssistantCard();

  /// 此刻的样子，记进对话记录。[tool] 是放出它的工具。按了以后换上了结果的，记换上的那几张；不用记的
  /// 为空。
  List<CardSnapshot> snapshot(String tool);

  /// 自动任务在后台放出时记成什么，不用记的为空。
  TaskCardRecord? taskRecord(String tool);
}

/// 只供看的：照内容记进对话记录，重开时原样画。
sealed class DisplayCard extends AssistantCard {
  const DisplayCard();

  Map<String, Object?> toJson();

  /// 没有对应的组件，答完接在回答最后。别的放不放由模型用组件决定。
  bool get standalone => false;

  @override
  List<CardSnapshot> snapshot(String tool) => const [];

  @override
  TaskCardRecord? taskRecord(String tool) => null;

  /// 读回 [toJson] 写的。认不出的为空。
  static DisplayCard? fromJson(Map<String, dynamic> j) => switch (j['type']) {
        'courses' => CoursesCard(
            day: DateTime.parse(j['day'] as String),
            courses: [for (final c in (j['courses'] as List).cast<Map<String, dynamic>>()) CourseEntry.fromJson(c)],
            notes: (j['notes'] as List).cast<String>(),
          ),
        'grades' => GradesCard(
            term: j['term'] as String,
            rows: [for (final r in (j['rows'] as List).cast<Map<String, dynamic>>()) GradeRow.fromJson(r)],
            gpa: j['gpa'] as String?,
            pending: (j['pending'] as List? ?? const []).cast<String>(),
            mayBeWithheld: j['mayBeWithheld'] as bool? ?? false,
          ),
        'balance' => BalanceCard(balance: j['balance'] as int?, dorm: j['dorm'] as String?, kwh: (j['kwh'] as num?)?.toDouble()),
        'locationOff' => const LocationOffCard(),
        'child' => ChildCard(kind: j['kind'] as String, id: j['id'] as String, name: j['name'] as String, agent: j['agent'] as String?),
        // 以前只有做应用。
        'appBuild' => ChildCard(kind: 'build', id: j['project'] as String, name: j['name'] as String? ?? ''),
        _ => null,
      };
}

/// 能按的：背后是 [action]。重开时按快照重建（见 `chat_cards.dart`）。
sealed class ActionCard<T extends CardAction> extends AssistantCard {
  const ActionCard();

  T get action;

  /// 「始终允许」确认部分，没有的为空。
  PendingConfirm? get confirming => null;

  /// 还等着用户按，或正在办。
  bool get open => false;

  /// 同一个 [action] 会随几次回答放出好几张，只留最后那张。
  bool get reissued => false;

  @override
  TaskCardRecord? taskRecord(String tool) => snapshot(tool).firstOrNull?.record;
}

CardSnapshot _confirm(String tool, String title, List<String> lines, {String intent = '', bool declined = false}) => (
      record: ConfirmRecord(tool: tool, intent: intent, title: title, lines: lines),
      outcome: declined ? CardOutcome.declined : null,
    );

CardSnapshot _done(ActionKind kind, String title, {List<String> lines = const [], bool undone = false}) => (
      record: DoneRecord(title: title, lines: lines, action: kind.name),
      outcome: undone ? CardOutcome.undone : null,
    );

List<CardSnapshot> _resulting(ResultingAction action, String tool) =>
    [for (final card in action.result?.cards ?? const <AssistantCard>[]) ...card.snapshot(tool)];

/// 某一天的课，沿用课程色块。
class CoursesCard extends DisplayCard {
  const CoursesCard({required this.day, required this.courses, required this.notes});

  final DateTime day;
  final List<CourseEntry> courses;

  /// 这天的校历备注（调课、放假）。
  final List<String> notes;

  @override
  Map<String, Object?> toJson() =>
      {'type': 'courses', 'day': day.toIso8601String(), 'courses': [for (final c in courses) c.toJson()], 'notes': notes};
}

class CourseEntry {
  const CourseEntry({
    required this.name,
    required this.location,
    required this.from,
    required this.to,
    required this.tint,
  });

  final String name;
  final String location;
  final DateTime from;
  final DateTime to;

  /// 课程色板的序号；本机还没有这门课的配色时为空。
  final int? tint;

  Map<String, Object?> toJson() =>
      {'name': name, 'location': location, 'from': from.toIso8601String(), 'to': to.toIso8601String(), 'tint': ?tint};

  factory CourseEntry.fromJson(Map<String, dynamic> j) => CourseEntry(
        name: j['name'] as String,
        location: j['location'] as String,
        from: DateTime.parse(j['from'] as String),
        to: DateTime.parse(j['to'] as String),
        tint: j['tint'] as int?,
      );
}

/// 一个学期的成绩。
class GradesCard extends DisplayCard {
  const GradesCard({
    required this.term,
    required this.rows,
    required this.gpa,
    this.pending = const [],
    this.mayBeWithheld = false,
  });

  final String term;
  final List<GradeRow> rows;

  /// 学校系统给的这学期平均学分绩点；系统不给就是空。
  final String? gpa;

  /// 本学期课表里有、还没登分的课。不是本学期或没取到课表时为空。
  final List<String> pending;

  /// 有没评教的课：[pending] 里可能有已经登分、只是评教前不给看的。
  final bool mayBeWithheld;

  @override
  Map<String, Object?> toJson() => {
        'type': 'grades',
        'term': term,
        'rows': [for (final r in rows) r.toJson()],
        'gpa': ?gpa,
        'pending': pending,
        'mayBeWithheld': mayBeWithheld,
      };
}

class GradeRow {
  const GradeRow({required this.course, required this.credits, required this.score});

  final String course;
  final num credits;
  final String score;

  Map<String, Object?> toJson() => {'course': course, 'credits': credits, 'score': score};

  factory GradeRow.fromJson(Map<String, dynamic> j) =>
      GradeRow(course: j['course'] as String, credits: j['credits'] as num, score: j['score'] as String);
}

/// 校园卡余额与宿舍电量，复用余额磁贴与电费磁贴的样子。
class BalanceCard extends DisplayCard {
  const BalanceCard({required this.balance, required this.dorm, required this.kwh});

  /// 余额，单位分。没取到为空。
  final int? balance;

  /// 宿舍的门牌，没绑定或没取到为空。
  final String? dorm;
  final double? kwh;

  @override
  Map<String, Object?> toJson() => {'type': 'balance', 'balance': ?balance, 'dorm': ?dorm, 'kwh': ?kwh};
}

/// 没有位置权限：「未获得位置权限」与「前往设置」。
class LocationOffCard extends DisplayCard {
  const LocationOffCard();

  @override
  bool get standalone => true;

  @override
  Map<String, Object?> toJson() => {'type': 'locationOff'};
}

/// 主对话交办的一件单独在办的事（见 `agents.dart`）：名字、办到哪了。进度看的是那件事本身，记录里只存
/// 是哪一件与名字。
class ChildCard extends DisplayCard {
  const ChildCard({required this.kind, required this.id, required this.name, this.agent});

  /// 同 `ChildPart.kind`。
  final String kind;
  final String id;
  final String name;

  /// 同 `ChildPart.agent`。
  final String? agent;

  @override
  bool get standalone => true;

  /// 刚交办时的样子。
  ChildPart get part => ChildPart(kind: kind, id: id, name: name, agent: agent, outcome: ChildOutcome.update);

  @override
  Map<String, Object?> toJson() => {'type': 'child', 'kind': kind, 'id': id, 'name': name, 'agent': ?agent};
}

/// 助手刚约下的一段空间，卡上能撤销。
class SpaceBookedCard extends ActionCard<SpaceBooking> {
  const SpaceBookedCard(this.booking);

  final SpaceBooking booking;

  @override
  SpaceBooking get action => booking;

  @override
  List<CardSnapshot> snapshot(String tool) => [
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
      ];
}

/// 等用户按「预约」的一段：授权关没有放行，做成了待确认卡片。
class PendingBookingCard extends ActionCard<PendingBooking> {
  const PendingBookingCard(this.booking);

  final PendingBooking booking;

  @override
  PendingBooking get action => booking;

  @override
  PendingConfirm get confirming => booking.confirm;

  @override
  bool get open => booking.state == PendingBookingState.pending || booking.state == PendingBookingState.booking;

  @override
  List<CardSnapshot> snapshot(String tool) {
    if (booking.state == PendingBookingState.booked) return _resulting(booking, tool);
    final slot = booking.slot;
    return [
      _confirm(
        tool,
        slot.place,
        [cardSpan(dayOf(slot.date).add(slot.from), dayOf(slot.date).add(slot.to))],
        intent: booking.confirm.intent,
        declined: booking.state == PendingBookingState.declined,
      ),
    ];
  }
}

/// 待确认的一件事（报名、访客预约、挂失、提交评教）。
class PendingActionCard extends ActionCard<PendingAction> {
  const PendingActionCard(this.action);

  @override
  final PendingAction action;

  @override
  PendingConfirm get confirming => action.confirm;

  @override
  bool get open => action.state == PendingActionState.pending || action.busy;

  @override
  List<CardSnapshot> snapshot(String tool) => action.state == PendingActionState.done
      ? _resulting(action, tool)
      : [
          _confirm(
            tool,
            action.title,
            action.lines,
            intent: action.confirm.intent,
            declined: action.state == PendingActionState.declined,
          ),
        ];
}

/// 自动任务后台没办成、等用户按「办理」的一步。只由记录重建，不再记一遍。
class TaskConfirmCard extends ActionCard<TaskConfirm> {
  const TaskConfirmCard(this.confirm);

  final TaskConfirm confirm;

  @override
  TaskConfirm get action => confirm;

  @override
  List<CardSnapshot> snapshot(String tool) => throw StateError('任务待确认卡只由记录重建');
}

/// 办成的一件事，能撤回的带撤回键。
class ActionResultCard extends ActionCard<ActionResult> {
  const ActionResultCard(this.result);

  final ActionResult result;

  @override
  ActionResult get action => result;

  @override
  List<CardSnapshot> snapshot(String tool) =>
      [_done(result.kind, result.title, lines: result.lines, undone: result.state == ActionResultState.undone)];
}

/// 一个事项的须知与本人声明，等用户按「确认」。随申请卡一起出现，不单独记。
class DeclarationCard extends ActionCard<HallDeclaration> {
  const DeclarationCard(this.declaration);

  final HallDeclaration declaration;

  @override
  HallDeclaration get action => declaration;

  @override
  List<CardSnapshot> snapshot(String tool) => const [];
}

/// 等用户按「取消预约」的一条预约。
class CancelBookingCard extends ActionCard<BookingCancellation> {
  const CancelBookingCard(this.cancellation);

  final BookingCancellation cancellation;

  @override
  BookingCancellation get action => cancellation;

  @override
  PendingConfirm? get confirming => cancellation.pending;

  @override
  bool get open =>
      cancellation.state == CancellationState.pending || cancellation.state == CancellationState.cancelling;

  @override
  List<CardSnapshot> snapshot(String tool) {
    final lines = [cancellation.periodText];
    final pending = cancellation.pending;
    if (pending == null || cancellation.state == CancellationState.cancelled) {
      return [_done(ActionKind.bookingCancel, cancellation.place, lines: lines)];
    }
    return [
      _confirm(
        tool,
        cancellation.place,
        lines,
        intent: pending.intent,
        declined: cancellation.state == CancellationState.declined,
      ),
    ];
  }
}

/// 一张代填的报修单。同一张可能出现在几次回答里，只有 [version] 是最新的那张画按钮。
class RepairFillCard extends ActionCard<RepairFilling> {
  const RepairFillCard(this.filling, this.version);

  final RepairFilling filling;
  final int version;

  @override
  RepairFilling get action => filling;

  @override
  PendingConfirm? get confirming => filling.pending;

  @override
  bool get open => filling.state == RepairFillState.filling || filling.state == RepairFillState.submitting;

  @override
  List<CardSnapshot> snapshot(String tool) => filling.state == RepairFillState.submitted
      ? [_done(ActionKind.applicationSubmit, filling.form.name)]
      : [_confirm(tool, filling.form.name, const [])];

  @override
  TaskCardRecord taskRecord(String tool) => throw StateError('后台放出了报修单：报修不在自动任务里办');
}

/// 一个自动任务（原型第 1 屏「已创建自动任务」）：检查时间、执行、授权、结束，底部
/// 「修改」「删除任务」。
class TaskCard extends ActionCard<TaskHandle> {
  const TaskCard(this.handle, {this.updated = false});

  final TaskHandle handle;

  /// 改过以后放出来的，写「已修改」。
  final bool updated;

  @override
  TaskHandle get action => handle;

  @override
  List<CardSnapshot> snapshot(String tool) => [_done(updated ? ActionKind.taskUpdate : ActionKind.taskCreate, handle.task.name, undone: handle.deleted)];
}

/// 一份代填的申请。同一份申请可能出现在几次回答里，只有 [version] 是最新的那张画
/// 整份表与提交按钮。
class HallFillCard extends ActionCard<HallFilling> {
  const HallFillCard(this.filling, this.version);

  final HallFilling filling;
  final int version;

  @override
  HallFilling get action => filling;

  @override
  PendingConfirm? get confirming => filling.pending;

  @override
  bool get open => filling.state == HallFillState.filling || filling.state == HallFillState.submitting;

  @override
  bool get reissued => true;

  TaskCardRecord get _application => ApplicationRecord(
        matterId: filling.matter.id,
        matter: filling.matter.name,
        appointmentId: filling.reserveId,
        form: snapshotForm(filling),
      );

  @override
  List<CardSnapshot> snapshot(String tool) => [
        if (!open)
          _done(ActionKind.applicationSubmit, filling.matter.name, undone: filling.state == HallFillState.revoked)
        // 从预约转来的表带着预约号重开、仍可补交；别的已过期。
        else if (filling.reserveId != null)
          (record: _application, outcome: null)
        else
          _confirm(tool, filling.matter.name, const []),
      ];

  /// 任务对话里的都能接着补，不论从哪里来的。
  @override
  TaskCardRecord? taskRecord(String tool) => open ? _application : super.taskRecord(tool);
}

/// 一封起草中的邮件。同一份草稿可能出现在几次回答里，只有 [version] 是最新的那张画正文与
/// 「编辑」「发送」。
class MailDraftCard extends ActionCard<MailDraft> {
  const MailDraftCard(this.draft, this.version);

  final MailDraft draft;
  final int version;

  @override
  MailDraft get action => draft;

  @override
  bool get open => draft.state != MailDraftState.sent;

  @override
  bool get reissued => true;

  @override
  List<CardSnapshot> snapshot(String tool) =>
      [(record: MailRecord(MailDraftData.of(draft, version: version)), outcome: null)];

  @override
  TaskCardRecord taskRecord(String tool) => throw StateError('后台放出了邮件草稿：自动任务里没有邮箱的工具');
}
