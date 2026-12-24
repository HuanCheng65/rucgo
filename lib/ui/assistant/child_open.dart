import 'package:flutter/widgets.dart';

import '../today/tiles/tile_specs.dart' show TodayNav;

/// 从对话里点开一件单独办的事要用的：由主对话页给，画卡片的地方不必认识它。
class ChildOpen extends InheritedWidget {
  const ChildOpen({super.key, required this.nav, required this.openTask, required super.child});

  final TodayNav nav;

  /// 打开一个自动任务的对话。
  final void Function(String task) openTask;

  static ChildOpen? of(BuildContext context) => context.getInheritedWidgetOfExactType<ChildOpen>();

  @override
  bool updateShouldNotify(ChildOpen old) => false;
}
