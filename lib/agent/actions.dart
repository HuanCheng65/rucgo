/// 写操作在卡片上的那一半：用户按「撤销」「取消预约」「提交申请」时真正去做的事。
///
/// 工具只把事情办到能撤回的程度（预约），或者只登记、不执行（取消预约、提交申请），
/// 剩下那一步留给卡片上的按钮。这里的对象由工具造出来，放进卡片里，界面按它的
/// 状态画、按下时调它的方法；做完了经 [CardAction.onActed] 告诉对话，记进过程，
/// 下一问时一并告诉模型。
library;

import 'package:flutter/foundation.dart';

import '../systems/booking/booking.dart';
import '../systems/reserve/reserve.dart';
import '../systems/visitor/visitor.dart';
import 'assistant_data.dart';
import 'authorization.dart';
import 'chat.dart';
import 'results.dart';
import 'tasks/task.dart';
import 'tasks/task_store.dart';
import 'tools/format.dart';

/// 卡片上由用户按下才做的一步，做完了。
class CardActed {
  const CardActed({required this.kind, required this.modelNote, this.done});

  final CardActionKind kind;

  /// 下一问时告诉模型的那句话。
  final String modelNote;

  /// 记进核对记录的那一行（已办理了什么）；为空用 [modelNote]。
  final String? done;
}

enum CardActionKind {
  undoBooking,
  cancelBooking,
  submitApplication,
  changePurpose,
  swapRoom,

  /// 在待确认卡片上按了「预约」。
  confirmBooking,

  /// 在待确认卡片上按了「暂不……」。
  declined,

  /// 确认了一个事项的须知与本人声明。
  declare,

  /// 撤回了刚提交的申请。
  revokeApplication,

  /// 在待确认卡片上按了主键（报名、预约访客、挂失、解挂、提交评教）。
  confirmAction,

  /// 在结果卡上撤回了刚办的那件（取消报名、取消访客预约、解挂、重新挂失）。
  undoAction,

  /// 在任务卡上删除了自动任务。
  deleteTask,

  /// 按「发送」发出了 Remi 起草的邮件。
  sendMail,
}

/// 第 2 期各写操作办的是哪一件，界面据此查 l10n 写按钮与状态。
enum ActionKind {
  activityJoin,
  visitorBook,
  cardLoss,
  cardUnloss,
  evaluationSubmit,
  taskCreate,
  taskUpdate,
  taskCancel,
  taskBooking,

  /// 重开的旧对话里约下的空间（见 `rebuildChatCard`）。
  spaceBooking,

  /// 自动任务后台交上的申请、取消的预约，与重开的旧对话里交过、取消过的：只显示结果。
  applicationSubmit,
  bookingCancel,

  /// 调用外部服务（MCP）里没声明只读的工具。
  externalTool,

  /// 调迷你应用公开的动作。
  appAction,

  /// 改待办与自己添加的日程。
  agendaAdd,
  agendaUpdate,
  agendaComplete,
  agendaRemove,
}

/// 卡片上能按、按了以后会换上结果的东西（待确认的预约与其他待确认的操作）。约成、
/// 办成以后换上的卡由对话另行接上。
abstract interface class ResultingAction {
  ToolOutput? get result;
}

/// 直接办成的一件事（报名、访客预约、挂失、提交评教），卡上写已办的状态；能撤回的给
/// 一个撤回键。
enum ActionResultState { done, undoing, undone }

class ActionResult extends CardAction {
  ActionResult({required this.kind, required this.title, required this.lines, required this.describe, this.undo});

  final ActionKind kind;

  /// 卡片标题：活动名、访客、校园卡、评教批次。
  final String title;

  /// 标题下的几行：时间地点、访客名单、卡号尾号、各门课。
  final List<String> lines;

  /// 写给模型的那一句：办的是哪一件。
  final String describe;

  /// 撤回；撤不回的为空。
  final Future<void> Function()? undo;

  ActionResultState state = ActionResultState.done;

  bool get canUndo => undo != null && state == ActionResultState.done;

  @override
  bool get busy => state == ActionResultState.undoing;

  Future<void> undoIt() async {
    final run = undo;
    if (run == null || state != ActionResultState.done) return;
    state = ActionResultState.undoing;
    notifyListeners();
    try {
      await run();
    } on Object {
      state = ActionResultState.done;
      notifyListeners();
      rethrow;
    }
    state = ActionResultState.undone;
    notifyListeners();
    onActed?.call(CardActed(kind: CardActionKind.undoAction, modelNote: '用户在卡片上撤回了：$describe。'));
  }
}

/// 待确认的一件事：授权关没有放行，用户按主键才办。办成以后整张换成结果卡。
enum PendingActionState { pending, running, done, declined }

class PendingAction extends CardAction implements ResultingAction {
  PendingAction({
    required this.kind,
    required this.title,
    required this.lines,
    required this.confirm,
    required this.describe,
    required this._run,
    this.confirmLabel,
  });

  final ActionKind kind;
  final String title;
  final List<String> lines;
  final PendingConfirm confirm;

  /// 写给模型的那一句：要办的是哪一件。
  final String describe;

  /// 主键上的字由服务端给的时候（活动的「候补报名」），照用；否则界面按 [kind] 查。
  final String? confirmLabel;

  final Future<ToolOutput> Function() _run;

  PendingActionState state = PendingActionState.pending;

  @override
  ToolOutput? result;

  @override
  bool get busy => state == PendingActionState.running;

  Future<void> run() async {
    if (state != PendingActionState.pending) return;
    state = PendingActionState.running;
    notifyListeners();
    final ToolOutput output;
    try {
      output = await _run();
    } on Object {
      state = PendingActionState.pending;
      notifyListeners();
      rethrow;
    }
    result = output;
    state = PendingActionState.done;
    notifyListeners();
    confirm.confirmed();
    onActed?.call(CardActed(
      kind: CardActionKind.confirmAction,
      modelNote: '用户在待确认卡片上确认了：$describe。已办理，结果：${encodeToolResult(output.data)}',
      done: '${confirm.intent}（用户在待确认卡片上确认）',
    ));
  }

  void decline() {
    if (state != PendingActionState.pending) return;
    state = PendingActionState.declined;
    confirm.decline();
    notifyListeners();
    onActed?.call(CardActed(kind: CardActionKind.declined, modelNote: '用户在待确认卡片上选择暂不办理：$describe。'));
  }
}

/// 卡片背后那个能按的东西。
abstract class CardAction extends ChangeNotifier {
  /// 由对话在收到卡片时接上。
  void Function(CardActed)? onActed;

  /// 正在做：按钮转圈，不能再按。
  bool get busy;
}

/// 预约了哪里、哪一段。
class BookedSlot {
  const BookedSlot({required this.place, required this.date, required this.from, required this.to, this.people});

  final String place;
  final DateTime date;
  final Duration from;
  final Duration to;

  /// 几人用；成长空间不问人数，为空。
  final int? people;

  String get describe => '${ymd(date)}（${weekdayName(date)}）${clockOf(from)}-${clockOf(to)} $place';
}

/// 预约之后能撤回的那条记录：研讨间这类空间的一条，或成长空间的一单。
sealed class BookingRecord {
  const BookingRecord();
}

class RoomRecord extends BookingRecord {
  const RoomRecord(this.reservation);

  final Reservation reservation;
}

class CommunityRecord extends BookingRecord {
  const CommunityRecord(this.order);

  final ReserveOrder order;
}

/// 报过名的一个活动；[registrationId] 取自报名状态，取消报名要用。
class ActivityRecord extends BookingRecord {
  const ActivityRecord({required this.activityId, required this.name, required this.time, required this.registrationId});

  final int activityId;
  final String name;

  /// 「2026-12-04（周五）14:00-16:00」。
  final String time;
  final int registrationId;
}

/// 一次访客预约（同一批的几天、几位一起）。[booking] 是这一批里的任一条，取消按批。
class VisitorRecord extends BookingRecord {
  const VisitorRecord(this.booking, {required this.visitors, required this.days});

  final VisitorBooking booking;

  /// 这一批的访客与日子，列出来、写进卡片用。
  final List<String> visitors;
  final List<DateTime> days;
}

Future<void> _cancel(AssistantData data, BookingRecord record) => switch (record) {
      RoomRecord(:final reservation) => data.cancelReservation(reservation),
      CommunityRecord(:final order) => data.cancelCommunity(order),
      ActivityRecord(:final registrationId) => data.cancelActivityRegistration(registrationId),
      VisitorRecord(:final booking) => data.cancelVisitor(booking),
    };

enum SpaceBookingState { booked, undoing, undone }

/// 预约的用途与可选的几种。学校系统改不了已有预约的用途，改用途是撤销以后按新用途
/// 重约同一段，见 [SpaceBooking.changePurpose]。
class PurposeChoice {
  PurposeChoice({required this.options, required this.current, required this.rebook});

  final List<UseType> options;
  UseType current;

  /// 按新用途约下同一段，返回新的记录；约成了却认不出时为空。
  final Future<BookingRecord?> Function(UseType) rebook;
}

/// 改用途时撤销成了、按新用途重约没成：原来那一段已经放掉了。
class RebookFailed implements Exception {
  const RebookFailed(this.cause);

  final Object cause;

  @override
  String toString() => '原预约已撤销，按新用途重约没有成功：$cause';
}

/// 换成这间：先约新的、再撤旧的时，新的约上了、旧的没撤掉。两条都在。
class SwapOldKept implements Exception {
  const SwapOldKept(this.cause);

  final Object cause;

  @override
  String toString() => '新的已约上，原来那条没有撤掉：$cause';
}

/// 刚约下的那一段能换去的另一处（同一天同一时段），由约的那个工具算好：空着、人数
/// 合得上、有同样的用途、不用另填。
class SwapTarget {
  SwapTarget({required this.place, required this.book, required this.stillFree, required this.purpose});

  final String place;

  /// 按原来的用途约下这一处的同一段，返回新的记录；约成了却认不出时为空。
  final Future<BookingRecord?> Function() book;

  /// 重新取一次占用：这一段在这一处是不是还空着。
  final Future<bool> Function() stillFree;

  /// 换过去以后这处的用途与重约办法。
  final PurposeChoice? purpose;
}

/// 助手刚约下的一段。能撤回，所以先约、再在卡片上给「撤销」。
class SpaceBooking extends CardAction {
  SpaceBooking({required this.slot, required this.record, required this.data, this.purpose});

  /// 约的是哪里、哪一段。「换成这间」以后换成新的那处。
  BookedSlot slot;

  /// 撤销要用的那条记录。约成了却没在记录里认出来时为空：那时不给撤销，由用户去
  /// 「我的预约」里取消。改过用途以后换成重约的那一条。
  BookingRecord? record;
  final AssistantData data;

  /// 用途。成长空间没有用途；认不出记录的也不给改（改要先撤销）。换了房间以后换成
  /// 新房间的那一份（重约要约新的那间）。
  PurposeChoice? purpose;

  /// 已经换去过的几处：列表里不再给「换成这间」。
  final swapped = <SwapTarget>{};

  SpaceBookingState state = SpaceBookingState.booked;

  /// 正在换用途。
  bool changing = false;

  bool get canUndo => record != null && state == SpaceBookingState.booked && !changing;

  bool get canChangePurpose => purpose != null && canUndo;

  @override
  bool get busy => state == SpaceBookingState.undoing || changing;

  bool canSwapTo(SwapTarget target) => canUndo && !swapped.contains(target) && target.place != slot.place;

  /// 换成同一时段的另一处。
  ///
  /// 先约新的、再撤旧的：新的没约上时原来那条还在。学校系统不让同一账号同一时段
  /// 约两条时，新的那一单会被拒（[BookingRejected]，别的错误原样抛出，什么都不动）；
  /// 这时再查一次新的那处，仍空着就认定是被原来那条挡
  /// 住了，退回先撤旧的、再约新的（与改用途同一个做法），新的仍没约上就是两头落空，
  /// 卡片变成「已撤销」，抛 [RebookFailed]。新的那处已经不空了，原样抛出，什么都没
  /// 变。先约新的成了、撤旧的失败时两条都在，抛 [SwapOldKept]，卡片换成新的那条。
  Future<void> swapTo(SwapTarget target) async {
    final old = record;
    if (old == null || !canSwapTo(target)) return;
    changing = true;
    notifyListeners();
    final from = slot.place;
    BookingRecord? fresh;
    try {
      fresh = await target.book();
    } on BookingRejected catch (first, stack) {
      final bool free;
      try {
        free = await target.stillFree();
      } on Object {
        changing = false;
        notifyListeners();
        rethrow;
      }
      if (!free) {
        changing = false;
        notifyListeners();
        Error.throwWithStackTrace(first, stack);
      }
      try {
        await _cancel(data, old);
      } on Object {
        changing = false;
        notifyListeners();
        rethrow;
      }
      try {
        fresh = await target.book();
      } on Object catch (error) {
        changing = false;
        record = null;
        state = SpaceBookingState.undone;
        notifyListeners();
        onActed?.call(CardActed(
          kind: CardActionKind.undoBooking,
          modelNote: '用户在卡片上要把 ${slot.describe} 换成 ${target.place}：原来的预约已撤销，新的没有约成（$error），该时段已释放。',
        ));
        throw RebookFailed(error);
      }
      _moved(target, fresh, from);
      return;
    } on Object {
      changing = false;
      notifyListeners();
      rethrow;
    }
    // 新的已约上，再撤旧的。
    try {
      await _cancel(data, old);
    } on Object catch (error) {
      _moved(target, fresh, from, oldKept: true);
      throw SwapOldKept(error);
    }
    _moved(target, fresh, from);
  }

  void _moved(SwapTarget target, BookingRecord? fresh, String from, {bool oldKept = false}) {
    slot = BookedSlot(place: target.place, date: slot.date, from: slot.from, to: slot.to, people: slot.people);
    record = fresh;
    purpose = target.purpose;
    swapped.add(target);
    changing = false;
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.swapRoom,
      modelNote: '用户在卡片上把 ${slot.describe} 从 $from 换成了 ${target.place}。'
          '${oldKept ? '原来 $from 那条没有撤掉，两条都还在，需要用户到「我的预约」里取消原来那条。' : ''}'
          '${fresh == null ? '新的这条约成了，但没在记录里认出来，卡片上不再给撤销。' : ''}',
    ));
  }

  /// 换用途：先撤销，再按新用途重约同一段。撤销失败时什么都没变，原样抛出；撤销成了、
  /// 重约失败时这一段已经放掉，卡片变成「已撤销」，抛 [RebookFailed]，并照样告诉模型。
  Future<void> changePurpose(UseType to) async {
    final choice = purpose;
    final old = record;
    if (choice == null || old == null || !canUndo || to.id == choice.current.id) return;
    changing = true;
    notifyListeners();
    try {
      await _cancel(data, old);
    } on Object {
      changing = false;
      notifyListeners();
      rethrow;
    }
    final from = choice.current.name;
    final BookingRecord? fresh;
    try {
      fresh = await choice.rebook(to);
    } on Object catch (error) {
      changing = false;
      record = null;
      state = SpaceBookingState.undone;
      notifyListeners();
      onActed?.call(CardActed(
        kind: CardActionKind.undoBooking,
        modelNote: '用户在卡片上把用途从「$from」改成「${to.name}」：原来 ${slot.describe} 的预约已撤销，按新用途重约没有成功（$error），该时段已释放。',
      ));
      throw RebookFailed(error);
    }
    choice.current = to;
    record = fresh;
    changing = false;
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.changePurpose,
      modelNote: '用户在卡片上把 ${slot.describe} 的用途从「$from」改成了「${to.name}」（撤销后按新用途重约了同一段）。'
          '${fresh == null ? '重约成了，但没在记录里认出新的这一条，卡片上不再给撤销。' : ''}',
    ));
  }

  /// 撤销。失败时回到「已预约」，把错误抛给界面。
  Future<void> undo() async {
    final record = this.record;
    if (record == null || state != SpaceBookingState.booked) return;
    state = SpaceBookingState.undoing;
    notifyListeners();
    try {
      await _cancel(data, record);
    } on Object {
      state = SpaceBookingState.booked;
      notifyListeners();
      rethrow;
    }
    state = SpaceBookingState.undone;
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.undoBooking,
      modelNote: '用户在卡片上按了「撤销」，${slot.describe} 的预约已撤销，该时段已释放。',
    ));
  }
}

/// 待确认卡片上的预约：授权关没有放行，由用户按「预约」才约。
enum PendingBookingState { pending, booking, booked, declined }

class PendingBooking extends CardAction implements ResultingAction {
  PendingBooking({
    required this.slot,
    required this.participants,
    required this.purpose,
    required this.confirm,
    required this._book,
  });

  /// 约哪里、哪一段。成长空间不问人数。
  final BookedSlot slot;

  /// 除本人以外的参与人学号或工号。
  final List<String> participants;
  final String? purpose;

  final PendingConfirm confirm;
  final Future<ToolOutput> Function() _book;

  PendingBookingState state = PendingBookingState.pending;

  /// 约成以后的结果：约下的那张卡（能撤销），或约下后要接着填的申请表。
  @override
  ToolOutput? result;

  @override
  bool get busy => state == PendingBookingState.booking;

  /// 约。失败时回到待确认，把错误抛给界面。
  Future<void> book() async {
    if (state != PendingBookingState.pending) return;
    state = PendingBookingState.booking;
    notifyListeners();
    final ToolOutput output;
    try {
      output = await _book();
    } on Object {
      state = PendingBookingState.pending;
      notifyListeners();
      rethrow;
    }
    result = output;
    state = PendingBookingState.booked;
    notifyListeners();
    confirm.confirmed();
    onActed?.call(CardActed(
      kind: CardActionKind.confirmBooking,
      modelNote: '用户在待确认卡片上按了「预约」，${slot.describe} 已办理，结果：${encodeToolResult(output.data)}',
      done: '${confirm.intent}（用户在待确认卡片上按了「预约」）',
    ));
  }

  void decline() {
    if (state != PendingBookingState.pending) return;
    state = PendingBookingState.declined;
    confirm.decline();
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.declined,
      modelNote: '用户在待确认卡片上按了「暂不预约」，没有预约 ${slot.describe}。',
    ));
  }
}

enum CancellationState { pending, cancelling, cancelled, declined }

/// 用户原有的一条预约，等用户在卡片上按「取消预约」。取消撤不回，所以模型只能把它
/// 放到这一步，不能自己取消。
class BookingCancellation extends CardAction {
  BookingCancellation({
    required this.place,
    required this.slot,
    required this.periodText,
    required this.record,
    required this.data,
    this.pending,
  });

  /// 授权关转来的待确认卡片：有「暂不取消」。直接取消的为空。
  final PendingConfirm? pending;

  /// 研讨间这类空间的记录有日期与起止；成长空间的一单不止一段、或服务端只给了一句话
  /// 时为空，只有地点与拼好的 [periodText]。
  final BookedSlot? slot;
  final String place;
  final String periodText;
  final BookingRecord record;
  final AssistantData data;

  CancellationState state = CancellationState.pending;

  @override
  bool get busy => state == CancellationState.cancelling;

  Future<void> cancel() async {
    if (state != CancellationState.pending) return;
    state = CancellationState.cancelling;
    notifyListeners();
    try {
      await _cancel(data, record);
    } on Object {
      state = CancellationState.pending;
      notifyListeners();
      rethrow;
    }
    state = CancellationState.cancelled;
    notifyListeners();
    pending?.confirmed();
    onActed?.call(CardActed(
      kind: CardActionKind.cancelBooking,
      modelNote: '用户在卡片上按了「取消预约」，$describe 的预约已取消。',
    ));
  }

  String get describe => slot?.describe ?? '$place $periodText';

  void decline() {
    if (state != CancellationState.pending) return;
    state = CancellationState.declined;
    pending?.decline();
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.declined,
      modelNote: '用户在待确认卡片上按了「暂不取消」，$describe 的预约保留。',
    ));
  }
}

/// [expired]：主对话里当时没按、重开旧对话时的待确认卡，按不了。
enum TaskConfirmState { pending, pressed, declined, expired }

/// 自动任务后台没办成、等用户按的一步。按「办理」等于用户在任务对话里说「办理：这一步」，
/// 由 Remi 重查后照办（见 `AuthSession.confirmOnce`）；按了就不再能按。
class TaskConfirm extends CardAction {
  TaskConfirm({required this.tool, required this.intent, required this.title, required this.lines, this.inTask = true});

  /// 自动任务对话里的；为假的是重开的主对话里由记录重建的（标题按 [tool] 写是哪一类事）。
  final bool inTask;

  /// 那一步的工具名与写给核对的那句。
  final String tool;
  final String intent;
  final String title;
  final List<String> lines;

  TaskConfirmState state = TaskConfirmState.pending;

  /// 由任务对话接上：把「办理：这一步」发出去。正在回答、发不出去时为假，卡片照旧待确认。
  bool Function(TaskConfirm)? onPress;

  @override
  bool get busy => false;

  /// [via] 是另外的发法：在主对话里按的，由主对话转给任务。
  void press([bool Function(TaskConfirm)? via]) {
    if (state != TaskConfirmState.pending) return;
    final send = via ?? onPress ?? (throw StateError('待确认卡没有接到任务对话上'));
    if (!send(this)) return;
    state = TaskConfirmState.pressed;
    notifyListeners();
  }

  void decline() {
    if (state != TaskConfirmState.pending) return;
    state = TaskConfirmState.declined;
    notifyListeners();
    onActed?.call(CardActed(kind: CardActionKind.declined, modelNote: '用户在待确认卡片上选择暂不办理：$intent。'));
  }
}

/// 卡片上的一个自动任务：删除、去自动任务页修改。删除只改任务的状态，后台不再查。
class TaskHandle extends CardAction {
  TaskHandle({required this.task, required this.store});

  AgentTask task;
  final TaskStore store;

  bool deleting = false;

  @override
  bool get busy => deleting;

  bool get deleted => task.state == TaskState.cancelled;

  Future<void> delete() async {
    if (deleted || deleting) return;
    deleting = true;
    notifyListeners();
    try {
      final current = await store.get(task.id) ?? task;
      task = current.copyWith(state: TaskState.cancelled);
      await store.put(task);
    } finally {
      deleting = false;
      notifyListeners();
    }
    onActed?.call(CardActed(kind: CardActionKind.deleteTask, modelNote: '用户在卡片上删除了自动任务「${task.name}」。'));
  }
}
