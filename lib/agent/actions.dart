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
import 'assistant_data.dart';
import 'tools/format.dart';

/// 卡片上由用户按下才做的一步，做完了。
class CardActed {
  const CardActed({required this.kind, this.number, required this.modelNote});

  final CardActionKind kind;

  /// 申请号这类要写进过程里的编号；没有为空。
  final String? number;

  /// 下一问时告诉模型的那句话。
  final String modelNote;
}

enum CardActionKind { undoBooking, cancelBooking, submitApplication }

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

  /// 几人用；社区空间不问人数，为空。
  final int? people;

  String get describe => '${ymd(date)} ${clockOf(from)}-${clockOf(to)} $place';
}

/// 预约之后能撤回的那条记录：研讨间这类空间的一条，或社区空间的一单。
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

Future<void> _cancel(AssistantData data, BookingRecord record) => switch (record) {
      RoomRecord(:final reservation) => data.cancelReservation(reservation),
      CommunityRecord(:final order) => data.cancelCommunity(order),
    };

enum SpaceBookingState { booked, undoing, undone }

/// 助手刚约下的一段。能撤回，所以先约、再在卡片上给「撤销」。
class SpaceBooking extends CardAction {
  SpaceBooking({required this.slot, required this.record, required this.data});

  final BookedSlot slot;

  /// 撤销要用的那条记录。约成了却没在记录里认出来时为空：那时不给撤销，由用户去
  /// 「我的预约」里取消。
  final BookingRecord? record;
  final AssistantData data;

  SpaceBookingState state = SpaceBookingState.booked;

  bool get canUndo => record != null && state == SpaceBookingState.booked;

  @override
  bool get busy => state == SpaceBookingState.undoing;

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

enum CancellationState { pending, cancelling, cancelled }

/// 用户原有的一条预约，等用户在卡片上按「取消预约」。取消撤不回，所以模型只能把它
/// 放到这一步，不能自己取消。
class BookingCancellation extends CardAction {
  BookingCancellation({
    required this.place,
    required this.slot,
    required this.periodText,
    required this.record,
    required this.data,
  });

  /// 研讨间这类空间的记录有日期与起止；社区空间的记录不带，那时为空，只有地点与
  /// 服务端拼好的 [periodText]。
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
    onActed?.call(CardActed(
      kind: CardActionKind.cancelBooking,
      modelNote: '用户在卡片上按了「取消预约」，${slot?.describe ?? '$place $periodText'} 的预约已取消。',
    ));
  }
}
