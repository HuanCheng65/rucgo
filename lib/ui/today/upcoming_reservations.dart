import '../../systems/booking/booking.dart';
import '../booking/room_timeline.dart';

/// 「今天」页的我的预约要列的：还有效、今天还没结束或者在明天的那几条。
///
/// 预约有时间属性，所以进「今天」；「我要订研讨室」没有，留在服务页。

/// 还有效、今天还没结束或者在明天的那几条，早的在前。第二项为真表示是明天的。
List<(Reservation, bool)> upcomingReservations(List<Reservation> records,
    {DateTime? now}) {
  final at = now ?? DateTime.now();
  final today = DateTime(at.year, at.month, at.day);
  final tomorrow = today.add(const Duration(days: 1));
  final sinceMidnight = at.difference(today);
  final picked = <(Reservation, bool)>[
    for (final r in records)
      if (r.active)
        if (r.date == today && r.to > sinceMidnight)
          (r, false)
        else if (r.date == tomorrow)
          (r, true),
  ];
  return picked
    ..sort((a, b) {
      final day = a.$1.date.compareTo(b.$1.date);
      return day != 0 ? day : a.$1.from.compareTo(b.$1.from);
    });
}

/// 一条预约的起止，如「15:00–17:00」。
String reservationSpan(Reservation r) => '${clockText(r.from)}–${clockText(r.to)}';
