import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/topology.dart';
import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import '../state/dependencies.dart';
import 'failure.dart';
import 'settings/account_page.dart';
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
    this.resize = false,
  });

  final AsyncValue<T> value;
  final Widget Function(T value) data;
  final VoidCallback onRetry;

  /// 下面还有别的东西时打开：几种状态不一样高，换的时候高度跟着过渡，见 [RucSwitcher.resize]。
  final bool resize;

  /// 没有旧数据时加载中显示什么。默认是居中的转圈。
  final Widget? loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      // 加载中、出错、数据三者之间淡入淡出，不硬切。同是数据、只是数值变了，原地
      // 更新：key 只分是哪一种状态。
      RucSwitcher(resize: resize, child: KeyedSubtree(key: ValueKey(_kind), child: _body(context, ref)));

  /// 此刻画的是哪一种。
  Object get _kind {
    final value = this.value;
    if (value.showsValue) return #data;
    if (value.hasError && !value.isLoading) return value.error.runtimeType;
    return #loading;
  }

  Widget _body(BuildContext context, WidgetRef ref) {
    final value = this.value;
    if (value.showsValue) return data(value.requireValue);
    if (value.hasError && !value.isLoading) {
      return switch (value.error!) {
        SessionExpired(:final system) && final expired => RucNeedsLogin(
            system: system,
            secondFactor: expired is SecondFactorRequired,
            onSignIn: () => signIn(context, ref, system)),
        // 系统明说当前身份不让用：重试与登录都没用，能做的是换身份。服务端的原话
        // 收在「复制错误信息」里，不摆在正文——那是给排查看的，不是给人读的。
        AccessDenied() && final denied => RucDenied(error: denied),
        final error => RucFailure(error: error, onRetry: onRetry),
      };
    }
    return loading ?? RucMessage.loading();
  }
}

/// 整页都取决于一块异步数据时用：数据到了，[data] 自己搭整页；没到之前，加载中、
/// 出错与需要登录照样摆在一张带标题的页面里，返回键与标题都在。
class RucAsyncPage<T> extends StatelessWidget {
  const RucAsyncPage({
    super.key,
    required this.title,
    this.longTitle = false,
    required this.value,
    required this.onRetry,
    required this.data,
  });

  final String title;
  final bool longTitle;
  final AsyncValue<T> value;
  final VoidCallback onRetry;
  final Widget Function(T value) data;

  @override
  Widget build(BuildContext context) => RucSwitcher(
        child: KeyedSubtree(
          key: ValueKey(value.showsValue),
          child: _page(),
        ),
      );

  Widget _page() => value.showsValue
      ? data(value.requireValue)
      : RucPage(
          title: title,
          longTitle: longTitle,
          children: [
            RucAsync(
              value: value,
              onRetry: onRetry,
              data: (_) => const SizedBox.shrink(),
            ),
          ],
        );
}

/// 当前身份用不了某个系统。所有页面共用这一种：一句话、一个「切换身份」。
class RucDenied extends StatelessWidget {
  const RucDenied({super.key, required this.error});

  final AccessDenied error;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucMessage(
      icon: Icons.block_rounded,
      text: l10n.accessDenied,
      actionLabel: l10n.actionSwitchIdentity,
      onAction: () => AccountPage.open(context),
      secondaryLabel: l10n.actionCopyError,
      onSecondary: () async {
        final messenger = ScaffoldMessenger.of(context);
        await Clipboard.setData(ClipboardData(text: '$error'));
        messenger.showRucSnackBar(l10n.errorCopied);
      },
    );
  }
}
