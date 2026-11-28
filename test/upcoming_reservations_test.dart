import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/ui/today/upcoming_reservations.dart';

Reservation _at(DateTime date, int fromHour, int toHour, {int status = 0}) =>
    Reservation(
      site: librarySite,
      id: '$date-$fromHour',
      roomName: '5-01学习室',
      date: date,
      from: Duration(hours: fromHour),
      to: Duration(hours: toHour),
      status: status,
      statusText: '',
      signText: '',
    );

void main() {
  final now = DateTime(2026, 11, 28, 14, 30);
  final today = DateTime(2026, 11, 28);
  final tomorrow = DateTime(2026, 11, 29);

  test('今天还没结束的与明天的，早的在前', () {
    final picked = upcomingReservations([
      _at(tomorrow, 9, 11),
      _at(today, 15, 17),
      _at(today, 13, 15), // 正在进行，还没结束
    ], now: now);

    expect(picked.map((p) => (p.$1.from.inHours, p.$2)),
        [(13, false), (15, false), (9, true)]);
  });

  test('已经结束的、取消了的、后天的都不要', () {
    final picked = upcomingReservations([
      _at(today, 8, 10),
      _at(today, 16, 18, status: 1),
      _at(DateTime(2026, 11, 30), 9, 11),
    ], now: now);

    expect(picked, isEmpty);
  });
}
