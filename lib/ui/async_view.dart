import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/topology.dart';
import '../design/components.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import '../state/dependencies.dart';
import 'failure.dart';
import 'web_page.dart';

/// 唤起 [system] 的登录；登录成功后让全应用的数据一起重取。
///
/// 登录态是共用的，所以完成登录的后果也是全局的：见 [signInEpochProvider]。
Future<bool> signIn(
    BuildContext context, WidgetRef ref, RemoteSystem system) async {
  final done = await presentLogin(context, ref, system);
  if (done && context.mounted) ref.read(signInEpochProvider.notifier).bump();
  return done;
}

extension ShownValue<T> on AsyncValue<T> {
  /// 有值、且不是一次已经结束的失败——这时该把值画出来。见 [RucAsync] 的次序。
  bool get showsValue => hasValue && !(hasError && !isLoading);
}

/// 把一块异步数据画出来：数据、需要登录、出错、加载中。所有页面共用这一种。
///
/// 次序有讲究：
/// - **出错优先于旧数据。**刷新失败时 Riverpod 仍留着上一次的值，若先看值，这次
///   失败就被旧数据盖住，用户看着过期的余额毫不知情。正在重试时不算，那时用户刚
///   点了重试，该看到的是旧数据或加载中，而不是原样不动的错误。
/// - **有值就显示值，哪怕正在刷新。**这正是从二级页回来、下拉刷新时不闪白的原因。
class RucAsync<T> extends ConsumerWidget {
  const RucAsync({
    super.key,
    required this.value,
    required this.data,
    required this.onRetry,
    this.loading,
  });

  final AsyncValue<T> value;
  final Widget Function(T value) data;
  final VoidCallback onRetry;

  /// 没有旧数据时加载中显示什么。默认是居中的转圈。
  final Widget? loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = this.value;
    if (value.showsValue) return data(value.requireValue);
    if (value.hasError && !value.isLoading) {
      return switch (value.error!) {
        SessionExpired(:final system) => RucNeedsLogin(
            system: system, onSignIn: () => signIn(context, ref, system)),
        // 系统明说不让用：照原话说，重试与登录都没用，不给按钮。
        AccessDenied(:final system, :final reason) => RucMessage(
            icon: Icons.block_rounded,
            text: '${system.label(L10n.of(context))}：$reason'),
        final error => RucFailure(error: error, onRetry: onRetry),
      };
    }
    return loading ?? RucMessage.loading();
  }
}
