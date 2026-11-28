import 'package:flutter/widgets.dart';

/// 让整个界面从头来过：换身份、退出登录之后用。
///
/// 做法是给最外层的 `ProviderScope` 换一个 key，它连同里面所有 provider 的状态
/// 一起重建。不用「作废再重取」：重取期间 provider 会接着显示上一个值，于是新身份
/// 会先看到旧身份的余额，哪怕只有一秒，那也是别人的数据。
class AppRestart extends StatefulWidget {
  const AppRestart({super.key, required this.builder});

  /// 用给出的 key 搭起整棵树。key 一换，树就是新的。
  final Widget Function(Key key) builder;

  static void restart(BuildContext context) {
    final state = context.findAncestorStateOfType<_AppRestartState>();
    if (state == null) throw StateError('界面树上没有 AppRestart');
    state._restart();
  }

  @override
  State<AppRestart> createState() => _AppRestartState();
}

class _AppRestartState extends State<AppRestart> {
  Key _key = UniqueKey();

  void _restart() => setState(() => _key = UniqueKey());

  @override
  Widget build(BuildContext context) => widget.builder(_key);
}
