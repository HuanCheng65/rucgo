import 'package:flutter/widgets.dart';

/// 点开一个自动任务的对话：去处由主对话页给，画卡片的地方不必认识它。
class ChildOpen extends InheritedWidget {
  const ChildOpen({super.key, required this.openTask, required super.child});

  final void Function(String task) openTask;

  static void Function(String task)? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ChildOpen>()?.openTask;

  @override
  bool updateShouldNotify(ChildOpen old) => false;
}
