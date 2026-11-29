import 'package:flutter/material.dart';

import 'motion.dart';
import 'tokens.dart';

/// 对话框。全应用的对话框都从这里弹：要用户拿主意的用 [showRucConfirm]，只是告知
/// 结果的用 [showRucNotice]，按钮由服务端决定的那种用 [showRucDialog]。
///
/// 对话框属于页面与层级转场：进来取 [Motion.page] / [Motion.pageCurve]，关上比进来
/// 快，取 [Motion.exit]。Material 的对话框只是淡入淡出，时长与曲线是它自己的一套；
/// 这里换成令牌。只有淡入淡出、没有位移，所以减少动态效果时照旧。

/// 对话框上的一个按钮：点了以 [value] 关上。
class RucDialogAction<T> {
  const RucDialogAction(this.label, this.value);

  final String label;
  final T value;
}

/// 弹一个对话框，按钮依次排在右下。点外面关上时（[barrierDismissible] 为真）得到
/// null。
///
/// [scrollable] 给内容可能很长的（服务端写的提示）：正文自己滚，按钮不被挤出去。
Future<T?> showRucDialog<T>(
  BuildContext context, {
  String? title,
  String? body,
  required List<RucDialogAction<T>> actions,
  bool barrierDismissible = true,
  bool scrollable = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push(_RucDialogRoute<T>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierDismissible: barrierDismissible,
    barrierColor: DialogTheme.of(context).barrierColor ?? Colors.black54,
    builder: (dialog) {
      final text = body == null ? null : Text(body, style: dialog.type.body);
      return AlertDialog(
        backgroundColor: dialog.colors.surface,
        title: title == null ? null : Text(title, style: dialog.type.heading),
        content: scrollable && text != null ? SingleChildScrollView(child: text) : text,
        actions: [
          for (final action in actions)
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(action.value),
              child: Text(action.label),
            ),
        ],
      );
    },
  ));
}

/// 要用户拿主意的确认框。点了 [confirm] 得到真；点 [dismiss] 或点外面关上得到假。
///
/// 文案的规矩见设计规范「按钮写动作」：[title] 写动作本身、不带问号，[confirm] 与它
/// 用同一个动词；[body] 写后果。[dismiss] 与 [confirm] 并排时要分得开：确认的是
/// 「取消预约」，这边就不能也叫「取消」。
Future<bool> showRucConfirm(
  BuildContext context, {
  String? title,
  required String body,
  required String confirm,
  required String dismiss,
}) async =>
    await showRucDialog<bool>(
      context,
      title: title,
      body: body,
      actions: [RucDialogAction(dismiss, false), RucDialogAction(confirm, true)],
    ) ==
    true;

/// 只是告知结果的提示框，一个按钮关上。
Future<void> showRucNotice(
  BuildContext context, {
  String? title,
  String? body,
  required String close,
}) =>
    showRucDialog<void>(
      context,
      title: title,
      body: body,
      actions: [RucDialogAction(close, null)],
    );

class _RucDialogRoute<T> extends DialogRoute<T> {
  _RucDialogRoute({
    required super.context,
    required super.builder,
    required super.themes,
    required super.barrierDismissible,
    required super.barrierColor,
  }) : super(
          traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
          animationStyle: const AnimationStyle(
            duration: Motion.page,
            curve: Motion.pageCurve,
            reverseCurve: Motion.exitCurve,
          ),
        );

  // DialogRoute 关上与打开用同一个时长，不认 AnimationStyle.reverseDuration。
  @override
  Duration get reverseTransitionDuration => Motion.exit;
}
