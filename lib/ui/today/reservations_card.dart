import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/booking.dart';
import '../../systems/booking/booking.dart';
import '../async_view.dart';
import '../booking/my_reservations_page.dart';
import '../booking/room_timeline.dart';

/// 「今天」页的我的预约：今天还没结束的、明天的。
///
/// 预约有时间属性，所以进「今天」；「我要订研讨室」没有，留在服务页。
///
/// **没有要去的预约时整张不出现**，不摆一张写着「暂无」的空卡片。出错时照常显示
/// 出来：需要登录是点一下就能解决的事，藏起来人就会以为自己没约。
class ReservationsCard extends ConsumerWidget {
  const ReservationsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final records = ref.watch(myReservationsProvider);
    if (!records.showsValue && !(records.hasError && !records.isLoading)) {
      return const SizedBox.shrink();
    }
    // 预约系统明说这个身份不能用（切到校友时就是这样）：那就没有可去的预约，
    // 卡片不出现。原因在预约页里照原话写着。
    if (records.error is AccessDenied && !records.isLoading) {
      return const SizedBox.shrink();
    }

    final upcoming =
        records.showsValue ? upcomingReservations(records.requireValue) : null;
    if (upcoming != null && upcoming.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: Gap.m - 2),
      child: RucCard(
        title: l10n.bookingMine,
        action: RucTextButton(
          label: l10n.actionMore,
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const MyReservationsPage())),
        ),
        child: RucAsync(
          value: records,
          onRetry: () => ref.invalidate(myReservationsProvider),
          data: (_) => Column(
            children: [
              for (final (record, tomorrow) in upcoming!)
                RucCompactRow(
                  title: record.roomName,
                  trailing: tomorrow
                      ? l10n.todayReservationTomorrow(_span(record))
                      : l10n.todayReservationToday(_span(record)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _span(Reservation r) =>
      '${clockText(r.from)}–${clockText(r.to)}';
}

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
