/// 本机的使用记录：人主动打开了哪个功能、「建议」磁贴的卡露面、被点开。
///
/// 只记直接点按：后台刷新、从通知或桌面小组件点进来的不算，所以记在点按的地方，不记
/// 在各功能的打开函数里。只存在本机，90 天以前的清掉；退出登录、换身份时整份清空。
/// 设置 › 今天里关了「按使用习惯推荐」就不记，也能在那里清除。
///
/// 另存几样从记录与流水算出来的小结论（常去的食堂、上次查活动列表的日期、见过的
/// 活动），算一次存下，免得每次重启都要重新取数。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dependencies.dart';
import 'sources.dart';
import 'today_settings.dart';

/// 记的是哪种事。
enum UsageAction {
  /// 主动打开了一个功能。目标是功能的名字（与磁贴、功能登记处的 id 相同）。
  open,

  /// 一张建议卡露面。目标是卡的种类。
  show,

  /// 点开了一张建议卡。
  tap,

  /// 早先的版本在长按「少推这类」时记这一笔；现在由设置里各类建议的档位代替（见
  /// [TodaySettings.levels]），不再写，读到也不计。
  less,
}

class UsageEvent {
  const UsageEvent(this.action, this.target, this.at);

  factory UsageEvent.fromJson(Map<String, dynamic> json) => UsageEvent(
        UsageAction.values.byName(json['a'] as String),
        json['t'] as String,
        DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
      );

  final UsageAction action;
  final String target;
  final DateTime at;

  Map<String, Object> toJson() => {'a': action.name, 't': target, 'at': at.millisecondsSinceEpoch};
}

abstract final class UsageKeys {
  static const log = 'usage.log';

  /// 常去的食堂（食堂热度里的食堂名），从流水算出来的。
  static const canteen = 'usage.canteen';

  /// 上次为「新活动」查活动列表是哪天（`2026-11-30`）。
  static const activitiesChecked = 'usage.activitiesChecked';

  /// 见过的活动：活动编号 → 第一次见到的日子（毫秒）。
  static const activitiesSeen = 'usage.activitiesSeen';

  static const all = {log, canteen, activitiesChecked, activitiesSeen};
}

/// 记录留多久。
const usageKeep = Duration(days: 90);

class UsageLog extends Notifier<List<UsageEvent>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  List<UsageEvent> build() {
    final saved = ref.watch(preferencesProvider).getString(UsageKeys.log);
    if (saved == null) return const [];
    final list = jsonDecode(saved);
    if (list is! List) throw FormatException('存的使用记录不是数组：$saved');
    return [for (final item in list) UsageEvent.fromJson(item as Map<String, dynamic>)];
  }

  /// 记一笔，顺手清掉 90 天以前的。关了「按使用习惯推荐」时不记。
  Future<void> add(UsageAction action, String target) async {
    if (!ref.read(todaySettingsProvider).habit) return;
    final now = ref.read(sourceClockProvider)();
    final cutoff = now.subtract(usageKeep);
    state = [
      for (final e in state)
        if (e.at.isAfter(cutoff)) e,
      UsageEvent(action, target, now),
    ];
    await _prefs.setString(UsageKeys.log, jsonEncode([for (final e in state) e.toJson()]));
  }

  /// 清除使用记录。之后建议按时间排序，直至重新积累记录。
  Future<void> clear() async {
    state = const [];
    await _prefs.remove(UsageKeys.log);
  }
}

final usageLogProvider = NotifierProvider<UsageLog, List<UsageEvent>>(UsageLog.new, name: 'usageLog');

/// 主动打开了 [feature]：在点按的地方调。
void recordOpen(BuildContext context, String feature) => unawaited(ProviderScope.containerOf(context, listen: false)
    .read(usageLogProvider.notifier)
    .add(UsageAction.open, feature));

/// 退出登录、换身份时清空：记录是这个人的习惯。
Future<void> forgetUsage(SharedPreferencesWithCache prefs) async {
  for (final key in UsageKeys.all) {
    await prefs.remove(key);
  }
}
