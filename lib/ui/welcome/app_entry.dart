import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion_kit.dart';
import '../../state/onboarding.dart';
import '../app_shell.dart';
import 'welcome_page.dart';

/// 启动后的第一屏：没登录过、也没看过欢迎页时是欢迎页，否则直接是外壳。
///
/// 要不要给欢迎页得读一下本机存的账号，第一帧推迟到读完：不先画一帧外壳再跳到
/// 欢迎页，也不先画一帧欢迎页再跳回来。
class AppEntry extends ConsumerStatefulWidget {
  const AppEntry({super.key});

  @override
  ConsumerState<AppEntry> createState() => _AppEntryState();
}

class _AppEntryState extends ConsumerState<AppEntry> {
  bool _deferred = true;

  /// 这次欢迎页要不要播开场：启动后第一屏就是它、而且从没播过。第一次拿到结果时
  /// 定下；换到过外壳以后，再回到欢迎页也不播。
  bool? _opening;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.deferFirstFrame();
  }

  static const _window = MethodChannel('rucgo/window');

  void _release() {
    if (!_deferred) return;
    _deferred = false;
    // 系统启动画面怎么退场：要播开场就直接撤掉，开场第一帧与它重合；否则照常淡出。
    _window.invokeMethod<void>('splashExit', _opening ?? false);
    WidgetsBinding.instance.allowFirstFrame();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final welcome = ref.watch(welcomeProvider);
    if (!welcome.isLoading) {
      _opening = welcome is AsyncData<bool> &&
          welcome.value &&
          (_opening ?? !ref.read(welcomeProvider.notifier).openingPlayed);
      // 读不出来是程序错误，照常抛出；放行第一帧，错误页才画得出来。
      _release();
    }
    final shown = switch (welcome) {
      AsyncData(:final value) => value,
      AsyncError(:final error, :final stackTrace) => Error.throwWithStackTrace(error, stackTrace),
      _ => null,
    };
    if (shown == null) return const SizedBox.shrink();
    // 欢迎页退场时外壳在底下淡入：登录页关上时，看到的已经是「今天」。
    return RucSwitcher(
      child: shown
          ? KeyedSubtree(
              key: const ValueKey('welcome'),
              child: WelcomePage(opening: _opening!),
            )
          : const KeyedSubtree(key: ValueKey('shell'), child: AppShell()),
    );
  }
}
