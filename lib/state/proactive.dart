/// Remi 主动说话的两种：每日简报与变化提醒，各自的开关。做这两件事的在
/// `plugins/builtin/one_chat/proactive.dart`。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../plugins/switches.dart';
import 'dependencies.dart';

/// 放进对话时写的来源，界面据此写出这一条是什么（见 `Conversations.post`）。
const briefingSource = 'builtin.one_chat.briefing';
const changesSource = 'builtin.one_chat.changes';

/// Remi Ally 这个插件的编号。
const allyPluginId = 'builtin.one_chat';

/// Remi Ally 开着没有。
final allyOnProvider = Provider<bool>((ref) {
  PluginSwitches.changes.addListener(ref.invalidateSelf);
  ref.onDispose(() => PluginSwitches.changes.removeListener(ref.invalidateSelf));
  return PluginSwitches.isOn(allyPluginId, byDefault: false);
}, name: 'allyOn');

abstract final class ProactiveKeys {
  static const briefing = 'proactive.briefing.on';
  static const changes = 'proactive.changes.on';

  /// 上次看到的样子，见 `Snapshot`。
  static const snapshot = 'proactive.snapshot';

  /// 哪一天发过几条变化提醒，形如「2026-12-23 1」。
  static const told = 'proactive.changes.told';

  static const all = {briefing, changes, snapshot, told};
}

/// 没动过的都是开着：启用 Remi Ally 就是要它主动说。
typedef ProactiveChoices = ({bool briefing, bool changes});

final proactiveProvider = NotifierProvider<ProactiveNotifier, ProactiveChoices>(ProactiveNotifier.new, name: 'proactive');

class ProactiveNotifier extends Notifier<ProactiveChoices> {
  @override
  ProactiveChoices build() {
    final prefs = ref.watch(preferencesProvider);
    return (
      briefing: prefs.getBool(ProactiveKeys.briefing) ?? true,
      changes: prefs.getBool(ProactiveKeys.changes) ?? true,
    );
  }

  Future<void> setBriefing(bool on) async {
    await ref.read(preferencesProvider).setBool(ProactiveKeys.briefing, on);
    state = (briefing: on, changes: state.changes);
  }

  Future<void> setChanges(bool on) async {
    await ref.read(preferencesProvider).setBool(ProactiveKeys.changes, on);
    state = (briefing: state.briefing, changes: on);
  }
}

/// 换身份、退出时：看到过的安排是上一个人的。两个开关留着。
Future<void> forgetProactive(SharedPreferencesWithCache prefs) async {
  await prefs.remove(ProactiveKeys.snapshot);
  await prefs.remove(ProactiveKeys.told);
}
