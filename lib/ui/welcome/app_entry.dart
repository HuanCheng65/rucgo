import 'package:flutter/material.dart';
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.deferFirstFrame();
  }

  void _release() {
    if (!_deferred) return;
    _deferred = false;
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
    // 读不出来是程序错误，照常抛出；放行第一帧，错误页才画得出来。
    if (!welcome.isLoading) _release();
    final shown = switch (welcome) {
      AsyncData(:final value) => value,
      AsyncError(:final error, :final stackTrace) => Error.throwWithStackTrace(error, stackTrace),
      _ => null,
    };
    if (shown == null) return const SizedBox.shrink();
    // 欢迎页退场时外壳在底下淡入：登录页关上时，看到的已经是「今天」。
    return RucSwitcher(
      child: shown
          ? const KeyedSubtree(key: ValueKey('welcome'), child: WelcomePage())
          : const KeyedSubtree(key: ValueKey('shell'), child: AppShell()),
    );
  }
}
