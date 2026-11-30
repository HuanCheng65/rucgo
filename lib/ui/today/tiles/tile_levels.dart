/// 各磁贴此刻有多要紧（[TileLevel]）。
///
/// 只看已经取到的数据：还在取、取失败时一律是平常——不知道的事不该显得要紧。
///
/// 电量、余额的阈值是磁贴自己的设置（[powerAlertOption]、[balanceAlertOption]）：
/// 低于它提醒，低于它的一半算紧急。一览替没放的磁贴说话时用默认值。
library;

import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:intl/intl.dart';

import '../../../l10n/l10n.dart';
import '../../../state/booking.dart';
import '../../../state/evaluation.dart';
import '../../../state/grade_watch.dart';
import '../../../state/hall.dart';
import '../../../state/portal.dart';
import '../../../state/smartcard.dart';
import '../../booking/room_timeline.dart';
import '../../card/card_format.dart';
import '../upcoming_reservations.dart';
import 'tile_options.dart';
import 'tile_surface.dart';

/// 读一个 provider：在界面里建造时传 `ref.watch`（数据变了跟着重算），只想看一眼、
/// 不想因此成为它的听众时传 `ref.read`。
typedef Watch = T Function<T>(ProviderListenable<T> provider);


/// 下一节课：一小时内开始提醒，十分钟内算紧急。正在上的课是平常：人已经在教室里了。
TileLevel scheduleLevel(Watch watch, TileConfig config) {
  final outlook = watch(scheduleOutlookProvider).value;
  final next = outlook?.remaining.firstOrNull;
  if (next == null) return TileLevel.calm;
  final until = next.from.difference(DateTime.now());
  if (until.isNegative) return TileLevel.calm;
  if (until <= const Duration(minutes: 10)) return TileLevel.urgent;
  if (until <= const Duration(hours: 1)) return TileLevel.attention;
  return TileLevel.calm;
}

/// 预约：今天的提醒，开始前半小时内（含已经开始、还没结束的）算紧急；明天的平常。
TileLevel reservationsLevel(Watch watch, TileConfig config) {
  final records = watch(myReservationsProvider).value;
  if (records == null) return TileLevel.calm;
  final upcoming = upcomingReservations(records);
  if (upcoming.isEmpty) return TileLevel.calm;
  final (first, tomorrow) = upcoming.first;
  if (tomorrow) return TileLevel.calm;
  final start = first.date.add(first.from);
  if (start.difference(DateTime.now()) <= const Duration(minutes: 30)) return TileLevel.urgent;
  return TileLevel.attention;
}

TileLevel powerLevel(Watch watch, TileConfig config) {
  final kwh = watch(dormPowerProvider).value?.power?.kwh;
  final alert = config.choice(powerAlertOption);
  if (kwh == null || alert == 'off') return TileLevel.calm;
  final below = double.parse(alert);
  if (kwh < below / 2) return TileLevel.urgent;
  if (kwh < below) return TileLevel.attention;
  return TileLevel.calm;
}

TileLevel balanceLevel(Watch watch, TileConfig config) {
  final cents = watch(cardAccountProvider).value?.balance;
  final alert = config.choice(balanceAlertOption);
  if (cents == null || alert == 'off') return TileLevel.calm;
  final below = int.parse(alert);
  if (cents < below ~/ 2) return TileLevel.urgent;
  if (cents < below) return TileLevel.attention;
  return TileLevel.calm;
}

/// 评教：批次开着、还有没提交的课就提醒；离截止不到三天（最后三天）算紧急。
TileLevel evaluationLevel(Watch watch, TileConfig config) {
  final reminder = watch(evaluationReminderProvider).value;
  if (reminder == null) return TileLevel.calm;
  return reminder.urgent(DateTime.now()) ? TileLevel.urgent : TileLevel.attention;
}

/// 新成绩：有新出分就提醒，不会紧急。
TileLevel newGradesLevel(Watch watch, TileConfig config) {
  final changes = watch(newGradesProvider).value;
  if (changes == null || changes.isEmpty) return TileLevel.calm;
  return TileLevel.attention;
}

/// 我的申请：上次看过以来有了结果就提醒，不会紧急。
TileLevel applicationsLevel(Watch watch, TileConfig config) {
  final updates = watch(hallUpdatesProvider).value;
  if (updates == null || updates.isEmpty) return TileLevel.calm;
  return TileLevel.attention;
}

/// 通知：有未读就提醒，不会紧急。
TileLevel noticesLevel(Watch watch, TileConfig config) {
  final items = watch(noticePreviewProvider).value?.items;
  if (items == null) return TileLevel.calm;
  return items.any((n) => !n.read) ? TileLevel.attention : TileLevel.calm;
}

// ---------------------------------------------------------------------------
// 一览：没放磁贴、又到了紧急的事，日期下面那一行说的话
// ---------------------------------------------------------------------------

/// 「8 分钟后 · 并行计算 · 公教二 2101」。不紧急就是 null。
String? scheduleGlance(Watch watch, L10n l10n) {
  if (scheduleLevel(watch, TileConfig.none) != TileLevel.urgent) return null;
  final next = watch(scheduleOutlookProvider).requireValue.remaining.first;
  final name = watch(scheduleCoursesProvider).value?[next.title]?.course ?? next.title;
  final minutes = next.from.difference(DateTime.now()).inMinutes;
  return [l10n.glanceInMinutes(minutes), name, if (next.location.isNotEmpty) next.location]
      .join(' · ');
}

/// 「25 分钟后 · 图书馆研讨室 A302」，已经开始的写「进行中」。
String? reservationsGlance(Watch watch, L10n l10n) {
  if (reservationsLevel(watch, TileConfig.none) != TileLevel.urgent) return null;
  final (first, _) = upcomingReservations(watch(myReservationsProvider).requireValue).first;
  final minutes = first.date.add(first.from).difference(DateTime.now()).inMinutes;
  final when = minutes > 0 ? l10n.glanceInMinutes(minutes) : l10n.glanceOngoing;
  return '$when · ${clockText(first.from)} ${first.roomName}';
}

String? balanceGlance(Watch watch, L10n l10n) {
  if (balanceLevel(watch, TileConfig.none) != TileLevel.urgent) return null;
  return l10n.glanceBalance(yuanSign(watch(cardAccountProvider).requireValue.balance));
}

String? powerGlance(Watch watch, L10n l10n) {
  if (powerLevel(watch, TileConfig.none) != TileLevel.urgent) return null;
  final kwh = watch(dormPowerProvider).requireValue.power!.kwh;
  return l10n.glancePower(NumberFormat('0.#').format(kwh));
}

/// 「还剩 5 天 · 评教 3 门未提交」，最后一天写「今天截止」。整个评教期都说，不只
/// 最后三天，见 [TileSpec.alwaysGlance]。
String? evaluationGlance(Watch watch, L10n l10n) {
  final reminder = watch(evaluationReminderProvider).value;
  if (reminder == null) return null;
  return '${evaluationDaysText(l10n, reminder.daysLeft(DateTime.now()))} · '
      '${l10n.glanceEvaluation(reminder.pending.length)}';
}

/// 「还剩 5 天」，最后一天「今天截止」。
String evaluationDaysText(L10n l10n, int days) =>
    days <= 0 ? l10n.evaluationLastDay : l10n.evaluationDaysLeft(days);
