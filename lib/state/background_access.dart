/// 准时的任务要的系统授权：现在缺哪一样，去过设置没有。界面在 `ui/background_notice.dart`。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../background/exact_alarm.dart';
import 'dependencies.dart';

abstract final class BackgroundKeys {
  /// 去过「省电策略」了。
  static const powerVisited = 'background.powerVisited';

  /// 提示过开启自启动了。
  static const autostartShown = 'background.autostartShown';

  static const all = {powerVisited, autostartShown};
}

/// 还缺的一样。都缺时先要闹钟：没有它连叫醒都不准。
enum BackgroundNeed { alarms, unrestricted }

final backgroundAccessProvider = AsyncNotifierProvider.autoDispose<BackgroundAccessNotifier, BackgroundAccess>(
  BackgroundAccessNotifier.new,
  name: 'backgroundAccess',
);

/// 去过「省电策略」没有。
final powerVisitedProvider = NotifierProvider<PowerVisitedNotifier, bool>(PowerVisitedNotifier.new, name: 'powerVisited');

class PowerVisitedNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(preferencesProvider).getBool(BackgroundKeys.powerVisited) ?? false;

  Future<void> mark() async {
    state = true;
    await ref.read(preferencesProvider).setBool(BackgroundKeys.powerVisited, true);
  }
}

/// 缺的那一样，没有缺的、还没读到的为空。
final backgroundNeedProvider = Provider.autoDispose<BackgroundNeed?>((ref) {
  final access = ref.watch(backgroundAccessProvider).value;
  if (access == null) return null;
  if (!access.alarms) return BackgroundNeed.alarms;
  if (access.unrestricted) return null;
  // 小米的旧系统选了「无限制」，读到的仍可能是没有允许。去过一次就不再提示。
  return access.isXiaomi && ref.watch(powerVisitedProvider) ? null : BackgroundNeed.unrestricted;
}, name: 'backgroundNeed');

class BackgroundAccessNotifier extends AsyncNotifier<BackgroundAccess> {
  @override
  Future<BackgroundAccess> build() {
    // 从系统设置回来时重读。
    final lifecycle = AppLifecycleListener(onResume: refresh);
    ref.onDispose(lifecycle.dispose);
    return ref.watch(exactAlarmProvider).access();
  }

  Future<BackgroundAccess> refresh() async {
    final access = await ref.read(exactAlarmProvider).access();
    if (ref.mounted) state = AsyncData(access);
    return access;
  }

  /// 这台手机要不要提示开启自启动。只提示一次：系统不告诉应用它开没开。
  Future<bool> takeAutostartHint(BackgroundAccess access) async {
    final preferences = ref.read(preferencesProvider);
    if (!access.managesAutostart || (preferences.getBool(BackgroundKeys.autostartShown) ?? false)) return false;
    await preferences.setBool(BackgroundKeys.autostartShown, true);
    return true;
  }
}
