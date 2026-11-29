/// 提醒用到的、跟着别的设置走的状态。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../reminders/reminder_thresholds.dart';
import 'today_tiles.dart';

/// 余额、电量提醒此刻用的阈值，跟着「今天」页磁贴的设置走。null 是磁贴上关了提醒。
final reminderThresholdsProvider = Provider<({int? balance, double? power})>((ref) {
  final slots = ref.watch(todayTilesProvider);
  final configs = ref.watch(tileConfigProvider);
  return (balance: balanceThreshold(slots, configs), power: powerThreshold(slots, configs));
}, name: 'reminderThresholds');
