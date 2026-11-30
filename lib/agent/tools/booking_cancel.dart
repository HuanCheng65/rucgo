import '../../systems/reserve/reserve.dart';
import '../actions.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 取消用户原有的预约。取消撤不回，所以这个工具不取消：它把那条预约放进一张卡片，
/// 卡片上有「取消预约」，用户按了才取消。
class BookingCancelTool extends AgentTool {
  const BookingCancelTool();

  @override
  String get name => 'booking_cancel';

  @override
  String get description => '取消用户自己的空间预约（研讨间、自习室、成长空间）。'
      '不给 booking 时列出还能取消的预约，每条一个编号 bk_1、bk_2……；'
      '给了 booking 时在回复下方放一张卡片，卡片上有「取消预约」按钮，用户按了才会取消。'
      '你不能直接取消，也不要说已经取消；告诉用户在卡片上确认即可。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'booking': {'type': 'string', 'description': '要取消的那条预约，给 bk_ 编号；不给就列出能取消的'},
        },
      };

  @override
  Set<String> get sites => {Sites.booking, Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => BookingCancelTopic(listing: args.string('booking') == null);

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final ref = args.string('booking');
    if (ref == null) return _list(context);
    final record = context.refs.get<BookingRecord>(ref, '预约');
    final cancellation = switch (record) {
      RoomRecord(:final reservation) => BookingCancellation(
          place: reservation.roomName,
          slot: BookedSlot(place: reservation.roomName, date: reservation.date, from: reservation.from, to: reservation.to),
          periodText: '',
          record: record,
          data: context.data,
        ),
      CommunityRecord(:final order) => BookingCancellation(
          place: order.resourceName,
          slot: null,
          periodText: order.periodText,
          record: record,
          data: context.data,
        ),
    };
    final card = CancelBookingCard(cancellation);
    return ToolOutput(
      data: {
        'waiting_for_user': '已在回复下方放好这条预约的卡片，用户按「取消预约」后才会取消。不要说已经取消。',
        'view': viewLine(ViewLayout.group, [ref]),
      },
      cards: [card],
      items: {ref: CancelItem(card)},
    );
  }

  Future<ToolOutput> _list(ToolContext context) async {
    final data = context.data;
    final items = <Map<String, Object?>>[];
    final views = <String, ViewItem>{};
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    try {
      for (final r in await data.reservations()) {
        if (!r.active || r.date.isBefore(context.today)) continue;
        final id = context.refs.put('bk', 'room:${r.site.system.id.name}:${r.id}', RoomRecord(r));
        views[id] = ReservationItem(place: r.roomName, status: r.statusText, date: r.date, from: r.from, to: r.to);
        items.add({
          'id': id,
          'place': r.roomName,
          'time': '${ymd(r.date)}（${weekdayName(r.date)}）${clockOf(r.from)}-${clockOf(r.to)}',
          'status': r.statusText,
        });
      }
    } on Object catch (error) {
      missing.add(failureEntry('研讨间等空间的预约', error));
      missingKinds.add(DataKind.reservations);
    }
    try {
      for (final ReserveOrder o in await data.communityOrders()) {
        if (!o.cancellable) continue;
        final id = context.refs.put('bk', 'community:${o.id}', CommunityRecord(o));
        views[id] = ReservationItem(place: o.resourceName, status: o.statusText, periodText: o.periodText);
        items.add({
          'id': id,
          'place': o.resourceName,
          'time': o.periodText,
          'status': o.statusText,
        });
      }
    } on Object catch (error) {
      missing.add(failureEntry('成长空间的预约', error));
      missingKinds.add(DataKind.communityReservations);
    }
    return ToolOutput(
      items: views,
      data: {
        if (views.isNotEmpty) 'view': viewLine(ViewLayout.list, views.keys.toList()),
        'bookings': items,
        if (items.isEmpty && missing.isEmpty) 'note': '没有能取消的预约',
        if (missing.isNotEmpty) 'missing': missing,
      },
      counts: {DataKind.reservations: items.length},
      missing: missingKinds,
    );
  }
}
