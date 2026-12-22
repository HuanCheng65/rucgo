import '../../actions/campus.dart';
import '../../systems/activities/activity.dart';
import '../../systems/reserve/reserve.dart';
import '../../systems/visitor/visitor.dart';
import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 取消用户原有的预约。取消撤不回，授权关按撤不回的操作处理：放行就直接取消，否则把
/// 那条预约放进待确认卡片，用户按「取消预约」才取消。
class BookingCancelTool extends WriteTool {
  const BookingCancelTool();

  @override
  Consequence get consequence => Consequence.irreversible;

  @override
  String get name => 'booking_cancel';

  @override
  String get description => '取消用户自己的预约：空间预约（研讨间、自习室、成长空间）、活动报名、访客预约。'
      '不给 booking 时列出还能取消的，每条一个编号 bk_1、bk_2……，kind 写明是哪一种；访客预约同一次提交的几天、几位一起取消；'
      '给了 booking 时取消那一条。用户要求取消时才给 booking。是否要用户先确认由 App 决定：'
      '结果里 cancelled 为 true 是已取消；有 waiting_for_user 是放到了待确认卡片上、用户按「取消预约」才取消，照结果如实说，不要说已经取消。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'booking': {'type': 'string', 'description': '要取消的那条预约，给 bk_ 编号；不给就列出能取消的'},
        },
      };

  @override
  Set<String> get sites => {Sites.booking, Sites.hall, Sites.activities, Sites.visitor};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => BookingCancelTopic(listing: args.string('booking') == null);

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final ref = args.string('booking');
    if (ref == null) return NoAction(await _list(context));
    final record = context.refs.get<BookingRecord>(ref, '预约');
    BookingCancellation cancellation({PendingConfirm? pending}) => switch (record) {
          RoomRecord(:final reservation) => BookingCancellation(
              place: reservation.roomName,
              slot: BookedSlot(place: reservation.roomName, date: reservation.date, from: reservation.from, to: reservation.to),
              periodText: '',
              record: record,
              data: context.data,
              pending: pending,
            ),
          CommunityRecord(:final order) => BookingCancellation(
              place: order.resourceName,
              slot: switch (order.periods) {
                [final p] => BookedSlot(place: order.resourceName, date: p.date, from: p.from, to: p.to),
                _ => null,
              },
              periodText: order.periodText,
              record: record,
              data: context.data,
              pending: pending,
            ),
          ActivityRecord(:final name, :final time) => BookingCancellation(
              place: name,
              slot: null,
              periodText: time,
              record: record,
              data: context.data,
              pending: pending,
            ),
          VisitorRecord(:final visitors, :final days) => BookingCancellation(
              place: visitors.join('、'),
              slot: null,
              periodText: _days(days),
              record: record,
              data: context.data,
              pending: pending,
            ),
        };
    final describe = cancellation().describe;
    return WriteStep(
      intent: switch (record) {
        RoomRecord(:final reservation) => cancelRoomStatement(reservation),
        CommunityRecord(:final order) => cancelCommunityStatement(order),
        ActivityRecord(:final name, :final time) => leaveActivityStatement(name, time),
        VisitorRecord(:final visitors, :final days) => cancelVisitorStatement(visitors, days),
      }.line,
      execute: () async {
        final done = cancellation();
        await done.cancel();
        final card = CancelBookingCard(done);
        return ToolOutput(
          data: {'cancelled': true, 'booking': describe, 'view': viewLine(ViewLayout.group, [ref])},
          cards: [card],
          items: {ref: CancelItem(card)},
        );
      },
      card: (confirm) {
        final card = CancelBookingCard(cancellation(pending: confirm));
        return ToolOutput(
          data: {
            'cancelled': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「取消预约」后才会取消。不要说已经取消。',
            'view': viewLine(ViewLayout.group, [ref]),
          },
          cards: [card],
          items: {ref: CancelItem(card)},
        );
      },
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
          'kind': '空间预约',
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
        views[id] = switch (o.periods) {
          [final p] => ReservationItem(place: o.resourceName, status: o.statusText, date: p.date, from: p.from, to: p.to),
          _ => ReservationItem(place: o.resourceName, status: o.statusText, periodText: o.periodText),
        };
        items.add({
          'id': id,
          'kind': '空间预约',
          'place': o.resourceName,
          'time': switch (o.periods) {
            [final p] => '${ymd(p.date)}（${weekdayName(p.date)}）${clockOf(p.from)}-${clockOf(p.to)}',
            _ => o.periodText,
          },
          'status': o.statusText,
        });
      }
    } on Object catch (error) {
      missing.add(failureEntry('成长空间的预约', error));
      missingKinds.add(DataKind.communityReservations);
    }
    // 报过名、还没结束的活动：能不能取消、取消要的报名记录标识都以学校此刻给的按钮为准。
    try {
      for (final a in await data.joinedActivities()) {
        if (!a.end.isAfter(context.now)) continue;
        final state = await data.activityRegistration(a.id);
        final registration = state.registrationId;
        if (state.action != RegistrationAction.cancel || registration == null) continue;
        final time = '${ymd(a.begin)}（${weekdayName(a.begin)}）${hm(a.begin)}-${hm(a.end)}';
        final id = context.refs.put('bk', 'activity:${a.id}', ActivityRecord(activityId: a.id, name: a.name, time: time, registrationId: registration));
        views[id] = ActivityItem(a.name, begin: a.begin, end: a.end, place: a.location);
        items.add({'id': id, 'kind': '活动报名', 'place': a.name, 'time': time});
      }
    } on Object catch (error) {
      missing.add(failureEntry('活动报名', error));
      missingKinds.add(DataKind.activities);
    }
    // 访客预约：按提交的那一批列，取消也是一批。
    try {
      final batches = <String, List<VisitorBooking>>{};
      for (final b in await data.visitorBookings()) {
        if (b.status.upcoming) (batches[b.visitBatch] ??= []).add(b);
      }
      for (final rows in batches.values) {
        final visitors = {for (final b in rows) b.name}.toList();
        final days = {for (final b in rows) DateTime(b.start.year, b.start.month, b.start.day)}.toList()..sort();
        final first = rows.first;
        final id = context.refs.put('bk', 'visitor:${first.visitBatch}', VisitorRecord(first, visitors: visitors, days: days));
        views[id] = VisitorItem(visitors: visitors.join('、'), from: first.start, to: first.end, campus: first.campus, status: first.status);
        items.add({'id': id, 'kind': '访客预约', 'place': '访客 ${visitors.join('、')}', 'time': _days(days)});
      }
    } on Object catch (error) {
      missing.add(failureEntry('访客预约', error));
      missingKinds.add(DataKind.visitorBookings);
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

String _days(List<DateTime> days) => [for (final d in days) '${ymd(d)}（${weekdayName(d)}）'].join('、');
