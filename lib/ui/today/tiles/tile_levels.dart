/// 各磁贴此刻有多要紧（[TileLevel]）。
///
/// 只看已经取到的数据：还在取、取失败时一律是平常——不知道的事不该显得要紧。
///
/// 阈值暂时写死在这里；以后做磁贴自己的设置时，电量、余额的阈值挪进设置。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../l10n/l10n.dart';
import '../../../state/booking.dart';
import '../../../state/grade_watch.dart';
import '../../../state/portal.dart';
import '../../../state/smartcard.dart';
import '../../booking/room_timeline.dart';
import '../../card/card_format.dart';
import '../upcoming_reservations.dart';
import 'tile_surface.dart';

/// 电量低于这么多度提醒，低于一半算紧急。
const powerAttentionKwh = 10.0;

/// 余额低于这么多分提醒；低于 [balanceUrgentCents]（大约一顿饭）算紧急。
const balanceAttentionCents = 2000;
const balanceUrgentCents = 1000;

/// 下一节课：一小时内开始提醒，十分钟内算紧急。正在上的课是平常：人已经在教室里了。
TileLevel scheduleLevel(WidgetRef ref) {
  final outlook = ref.watch(scheduleOutlookProvider).value;
  final next = outlook?.remaining.firstOrNull;
  if (next == null) return TileLevel.calm;
  final until = next.from.difference(DateTime.now());
  if (until.isNegative) return TileLevel.calm;
  if (until <= const Duration(minutes: 10)) return TileLevel.urgent;
  if (until <= const Duration(hours: 1)) return TileLevel.attention;
  return TileLevel.calm;
}

/// 预约：今天的提醒，开始前半小时内（含已经开始、还没结束的）算紧急；明天的平常。
TileLevel reservationsLevel(WidgetRef ref) {
  final records = ref.watch(myReservationsProvider).value;
  if (records == null) return TileLevel.calm;
  final upcoming = upcomingReservations(records);
  if (upcoming.isEmpty) return TileLevel.calm;
  final (first, tomorrow) = upcoming.first;
  if (tomorrow) return TileLevel.calm;
  final start = first.date.add(first.from);
  if (start.difference(DateTime.now()) <= const Duration(minutes: 30)) return TileLevel.urgent;
  return TileLevel.attention;
}

TileLevel powerLevel(WidgetRef ref) {
  final kwh = ref.watch(dormPowerProvider).value?.power?.kwh;
  if (kwh == null) return TileLevel.calm;
  if (kwh < powerAttentionKwh / 2) return TileLevel.urgent;
  if (kwh < powerAttentionKwh) return TileLevel.attention;
  return TileLevel.calm;
}

TileLevel balanceLevel(WidgetRef ref) {
  final cents = ref.watch(cardAccountProvider).value?.balance;
  if (cents == null) return TileLevel.calm;
  if (cents < balanceUrgentCents) return TileLevel.urgent;
  if (cents < balanceAttentionCents) return TileLevel.attention;
  return TileLevel.calm;
}

/// 新成绩：有新出分就提醒，不会紧急。
TileLevel newGradesLevel(WidgetRef ref) {
  final changes = ref.watch(newGradesProvider).value;
  if (changes == null || changes.isEmpty) return TileLevel.calm;
  return TileLevel.attention;
}

/// 通知：有未读就提醒，不会紧急。
TileLevel noticesLevel(WidgetRef ref) {
  final items = ref.watch(noticePreviewProvider).value?.items;
  if (items == null) return TileLevel.calm;
  return items.any((n) => !n.read) ? TileLevel.attention : TileLevel.calm;
}

// ---------------------------------------------------------------------------
// 一览：没放磁贴、又到了紧急的事，日期下面那一行说的话
// ---------------------------------------------------------------------------

/// 「8 分钟后 · 并行计算 · 公教二 2101」。不紧急就是 null。
String? scheduleGlance(WidgetRef ref, L10n l10n) {
  if (scheduleLevel(ref) != TileLevel.urgent) return null;
  final next = ref.watch(scheduleOutlookProvider).requireValue.remaining.first;
  final name = ref.watch(scheduleCoursesProvider).value?[next.title]?.course ?? next.title;
  final minutes = next.from.difference(DateTime.now()).inMinutes;
  return [l10n.glanceInMinutes(minutes), name, if (next.location.isNotEmpty) next.location]
      .join(' · ');
}

/// 「25 分钟后 · 图书馆研讨室 A302」，已经开始的写「进行中」。
String? reservationsGlance(WidgetRef ref, L10n l10n) {
  if (reservationsLevel(ref) != TileLevel.urgent) return null;
  final (first, _) = upcomingReservations(ref.watch(myReservationsProvider).requireValue).first;
  final minutes = first.date.add(first.from).difference(DateTime.now()).inMinutes;
  final when = minutes > 0 ? l10n.glanceInMinutes(minutes) : l10n.glanceOngoing;
  return '$when · ${clockText(first.from)} ${first.roomName}';
}

String? balanceGlance(WidgetRef ref, L10n l10n) {
  if (balanceLevel(ref) != TileLevel.urgent) return null;
  return l10n.glanceBalance(yuanSign(ref.watch(cardAccountProvider).requireValue.balance));
}

String? powerGlance(WidgetRef ref, L10n l10n) {
  if (powerLevel(ref) != TileLevel.urgent) return null;
  final kwh = ref.watch(dormPowerProvider).requireValue.power!.kwh;
  return l10n.glancePower(NumberFormat('0.#').format(kwh));
}
