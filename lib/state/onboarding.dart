import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dependencies.dart';

/// 首次引导存的键。要并进 `SettingKeys.all`。
abstract final class OnboardingKeys {
  /// 看过欢迎页：点了「先随便看看」或登录成功。
  static const welcomeSeen = 'onboarding.welcomeSeen';

  /// 看过「今天」页磁贴上的那条就地提示：点了「知道了」或长按过磁贴。
  static const tileTipSeen = 'onboarding.tileTipSeen';

  /// 欢迎页的开场播过：开始播就记下，中途退出、下次再打开也直接是终态。
  static const openingPlayed = 'onboarding.openingPlayed';

  static const all = {welcomeSeen, tileTipSeen, openingPlayed};
}

/// 启动时要不要先给欢迎页。
///
/// 只给第一次打开、还没登录过的人：本机记着登录过的账号（升级上来的老用户）就不给，
/// 并且记成看过，退出登录以后也不再出现。
class WelcomeNotifier extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    final prefs = ref.watch(preferencesProvider);
    if (prefs.getBool(OnboardingKeys.welcomeSeen) ?? false) return false;
    if (await ref.read(portalRepositoryProvider).hasAccount()) {
      await prefs.setBool(OnboardingKeys.welcomeSeen, true);
      return false;
    }
    return true;
  }

  /// 点了「先随便看看」或登录成功。
  Future<void> dismiss() async {
    await ref.read(preferencesProvider).setBool(OnboardingKeys.welcomeSeen, true);
    state = const AsyncData(false);
  }

  /// 欢迎页的开场播过没有。
  bool get openingPlayed =>
      ref.read(preferencesProvider).getBool(OnboardingKeys.openingPlayed) ?? false;

  Future<void> markOpeningPlayed() =>
      ref.read(preferencesProvider).setBool(OnboardingKeys.openingPlayed, true);
}

final welcomeProvider =
    AsyncNotifierProvider<WelcomeNotifier, bool>(WelcomeNotifier.new, name: 'welcome');

/// 「今天」页磁贴上的就地提示还要不要出。
class TileTipNotifier extends Notifier<bool> {
  @override
  bool build() => !(ref.watch(preferencesProvider).getBool(OnboardingKeys.tileTipSeen) ?? false);

  Future<void> dismiss() async {
    if (!state) return;
    state = false;
    await ref.read(preferencesProvider).setBool(OnboardingKeys.tileTipSeen, true);
  }
}

final tileTipProvider = NotifierProvider<TileTipNotifier, bool>(TileTipNotifier.new, name: 'tileTip');
