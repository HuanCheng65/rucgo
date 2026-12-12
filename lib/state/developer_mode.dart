import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dependencies.dart';

/// 开发者模式存的键。要并进 `SettingKeys.all`。
abstract final class DeveloperKeys {
  /// 开了开发者模式：「关于」页底部显示「调试」入口，设置搜索也搜得到调试页。
  static const mode = 'developer.mode';

  static const all = {mode};
}

/// 开发者模式：在「关于」页连点版本号开启，在调试页关闭。平时不显示调试入口。
class DeveloperModeNotifier extends Notifier<bool> {
  @override
  bool build() =>
      ref.watch(preferencesProvider).getBool(DeveloperKeys.mode) ?? false;

  Future<void> set(bool on) async {
    await ref.read(preferencesProvider).setBool(DeveloperKeys.mode, on);
    state = on;
  }
}

final developerModeProvider = NotifierProvider<DeveloperModeNotifier, bool>(
  DeveloperModeNotifier.new,
  name: 'developerMode',
);
