import 'package:flutter/widgets.dart';

import '../today/tiles/tile_specs.dart' show TodayNav;

/// 从对话里点开一件单独办的事要用的：由主对话页给，画卡片的地方不必认识它。
class ChildOpen extends InheritedWidget {
  const ChildOpen({super.key, required this.nav, required super.child});

  final TodayNav nav;

  static ChildOpen? of(BuildContext context) => context.getInheritedWidgetOfExactType<ChildOpen>();

  @override
  bool updateShouldNotify(ChildOpen old) => false;
}
