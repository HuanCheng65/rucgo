import 'package:flutter/material.dart';

import 'motion.dart';
import 'motion_kit.dart';
import 'tokens.dart';

/// 对话框。全应用的对话框都从这里弹：要用户拿主意的用 [showRucConfirm]，只是告知
/// 结果的用 [showRucNotice]，按钮由服务端决定的那种用 [showRucDialog]。
///
/// 对话框只给两种场合：不可逆的操作之前确认，以及必须读到的结果（提交失败、学校
/// 系统的提示）。可撤回的操作直接做；成功后的一句话用提示条。
///
/// **实色，不用玻璃。**正文常是学校系统的长提示，要读得清。与底下的页面靠遮罩
/// （[RucColors.scrim]）与色差分开，不加阴影、不加描边。
///
/// 对话框属于页面与层级转场：进来取 [Motion.page] / [Motion.pageCurve]，淡入并从
/// [_enterScale] 放大到原大，交代「它是压上来的一层」；关上比进来快，取 [Motion.exit]，
/// 只淡出、不缩回去：已经拿定的主意，不必再演一遍来路。减少动态效果时只淡入淡出。

/// 进来时从多大放大到原大。
const _enterScale = 0.94;

/// 对话框最宽多宽。宽屏上不拉成一长条，手机上左右各留 [pageInset]。
const _maxWidth = 340.0;

/// 对话框上的一个按钮：点了以 [value] 关上。
class RucDialogAction<T> {
  const RucDialogAction(this.label, this.value);

  final String label;
  final T value;
}

/// 弹一个按钮由服务端决定的对话框。点外面关上时（[barrierDismissible] 为真）得到
/// null。
///
/// 按钮的字由学校系统给，长短不定，所以一律上下排、各占整宽：[actions] 的最后一个
/// 是确认键，排在最上面、黑底；其余依次排在它下面、浅灰底。
///
/// [scrollable] 给内容可能很长的（服务端写的提示）：正文自己滚，按钮不被挤出去。
Future<T?> showRucDialog<T>(
  BuildContext context, {
  String? title,
  String? body,
  required List<RucDialogAction<T>> actions,
  bool barrierDismissible = true,
  bool scrollable = false,
}) =>
    _push<T>(
      context,
      barrierDismissible: barrierDismissible,
      builder: (dialog) => _RucDialog(
        title: title,
        body: body,
        scrollable: scrollable,
        vertical: true,
        actions: [
          for (final (i, action) in actions.reversed.indexed)
            _DialogButton(
              label: action.label,
              kind: i == 0 ? _Kind.primary : _Kind.secondary,
              onPressed: () => Navigator.of(dialog).pop(action.value),
            ),
        ],
      ),
    );

/// 几个选项一样重、必须选一个的对话框（迷你应用要一项权限）：都是浅灰底，点外面不关，按返回得到
/// null。[vertical] 时照给的先后上下排，否则等宽并排。
Future<T?> showRucQuestion<T>(
  BuildContext context, {
  Widget? leading,
  required String title,
  Widget? content,
  required List<RucDialogAction<T>> actions,
  required bool vertical,
}) =>
    _push<T>(
      context,
      barrierDismissible: false,
      builder: (dialog) => _RucDialog(
        leading: leading,
        title: title,
        body: null,
        content: content,
        scrollable: true,
        vertical: vertical,
        actions: [
          for (final action in actions)
            _DialogButton(
              label: action.label,
              kind: _Kind.secondary,
              onPressed: () => Navigator.of(dialog).pop(action.value),
            ),
        ],
      ),
    );

/// 要用户拿主意的确认框。点了 [confirm] 得到真；点 [dismiss] 或点外面关上得到假。
///
/// 文案的规矩见设计规范「按钮写动作」：[title] 写动作本身、不带问号，[confirm] 与它
/// 用同一个动词；[body] 写后果。[dismiss] 与 [confirm] 并排时要分得开：确认的是
/// 「取消预约」，这边就不能也叫「取消」。
///
/// 两键等宽并排，[dismiss] 在左。普通确认的确认键黑底，与主按钮同一种；[destructive]
/// 的（退出登录、清理、挂失、取消预约）不出黑键：两键都是浅灰底，确认键的字用人大
/// 红。红色只占文字这一小块，不做填充。
///
/// [content] 接在正文下面，给要对照着看的（续借前后的日期）。
///
/// [scrollable] 给正文可能很长的（迷你应用要提交的内容），同 [showRucDialog]。
Future<bool> showRucConfirm(
  BuildContext context, {
  String? title,
  required String body,
  Widget? content,
  required String confirm,
  required String dismiss,
  bool destructive = false,
  bool scrollable = false,
}) async =>
    await Navigator.of(context, rootNavigator: true).push(rucConfirmRoute(
      context,
      title: title,
      body: body,
      content: content,
      confirm: confirm,
      dismiss: dismiss,
      destructive: destructive,
      scrollable: scrollable,
    )) ==
    true;

/// [showRucConfirm] 压的那条路由。要自己拿着路由（照状态收起）的用它；压在根导航上。
Route<bool> rucConfirmRoute(
  BuildContext context, {
  String? title,
  required String body,
  Widget? content,
  required String confirm,
  required String dismiss,
  bool destructive = false,
  bool scrollable = false,
}) =>
    _route<bool>(
      context,
      barrierDismissible: true,
      builder: (dialog) => _RucDialog(
        title: title,
        body: body,
        content: content,
        scrollable: scrollable,
        vertical: false,
        actions: [
          _DialogButton(
            label: dismiss,
            kind: _Kind.secondary,
            onPressed: () => Navigator.of(dialog).pop(false),
          ),
          _DialogButton(
            label: confirm,
            kind: destructive ? _Kind.destructive : _Kind.primary,
            onPressed: () => Navigator.of(dialog).pop(true),
          ),
        ],
      ),
    );

/// 只是告知结果的提示框，一个整宽黑键关上。
Future<void> showRucNotice(
  BuildContext context, {
  String? title,
  String? body,
  required String close,
}) =>
    Navigator.of(context, rootNavigator: true).push(rucNoticeRoute(context, title: title, body: body, close: close));

/// [showRucNotice] 压的那条路由，用法同 [rucConfirmRoute]。
Route<void> rucNoticeRoute(
  BuildContext context, {
  String? title,
  String? body,
  required String close,
}) =>
    _route<void>(
      context,
      barrierDismissible: true,
      builder: (dialog) => _RucDialog(
        title: title,
        body: body,
        scrollable: false,
        vertical: true,
        actions: [
          _DialogButton(label: close, kind: _Kind.primary, onPressed: () => Navigator.of(dialog).pop()),
        ],
      ),
    );

/// 对话框按钮的三种样子：黑底白字；浅灰底、正文色的字；浅灰底、人大红的字。
enum _Kind { primary, secondary, destructive }

Future<T?> _push<T>(
  BuildContext context, {
  required bool barrierDismissible,
  required WidgetBuilder builder,
}) =>
    Navigator.of(context, rootNavigator: true)
        .push(_route<T>(context, barrierDismissible: barrierDismissible, builder: builder));

_RucDialogRoute<T> _route<T>(
  BuildContext context, {
  required bool barrierDismissible,
  required WidgetBuilder builder,
}) =>
    _RucDialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: Navigator.of(context, rootNavigator: true).context),
      barrierDismissible: barrierDismissible,
      barrierColor: context.colors.scrim,
      builder: builder,
    );

/// 对话框的标题。一行放不下时在「名字」后面断开，不把动作拆成两半（「读取余额与电 / 量」）。
class _Title extends StatelessWidget {
  const _Title(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final at = text.indexOf('」') + 1;
    if (at == 0 || at == text.length) return Text(text, style: style);
    double width(String s) {
      final p = TextPainter(
        text: TextSpan(text: s, style: DefaultTextStyle.of(context).style.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final w = p.width;
      p.dispose();
      return w;
    }

    return LayoutBuilder(
      builder: (context, box) {
        final (head, tail) = (text.substring(0, at), text.substring(at));
        final fits = width(text) <= box.maxWidth || width(head) > box.maxWidth || width(tail) > box.maxWidth;
        return Text(fits ? text : '$head\n$tail', semanticsLabel: text, style: style);
      },
    );
  }
}

class _RucDialog extends StatelessWidget {
  const _RucDialog({
    required this.title,
    required this.body,
    required this.scrollable,
    required this.vertical,
    required this.actions,
    this.leading,
    this.content,
  });

  /// 标题上面的图标。
  final Widget? leading;

  /// 正文不是一段字时用它；[body] 也给了的接在它下面。
  final Widget? content;

  final String? title;
  final String? body;
  final bool scrollable;

  /// 上下排（服务端给的按钮），还是两键等宽并排。
  final bool vertical;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final title = this.title;
    final body = this.body;
    final words = body == null ? null : Text(body, style: t.body);
    final text = switch ((words, content)) {
      (final words?, final content?) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [words, const SizedBox(height: Gap.l), content],
        ),
      (final words, final content) => words ?? content,
    };

    // 安全区由 DialogRoute 让出。
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset, vertical: Gap.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxWidth),
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: title ?? MaterialLocalizations.of(context).alertDialogLabel,
            child: Material(
              color: c.surface,
              shape: rucShape(Radii.sheet),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.all(Gap.xl),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (leading case final leading?) ...[leading, const SizedBox(height: Gap.l)],
                          if (title != null) _Title(title, style: t.heading),
                          if (title != null && text != null) const SizedBox(height: Gap.s),
                          if (text != null)
                            scrollable ? Flexible(child: SingleChildScrollView(child: text)) : text,
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
                    child: vertical
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: Gap.s,
                            children: actions,
                          )
                        // 一边的字换了行，两键照样一样高。
                        : IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: Gap.s,
                              children: [for (final a in actions) Expanded(child: a)],
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 对话框里的按钮：与主按钮一样厚，圆角与对话框同心。
class _DialogButton extends StatelessWidget {
  const _DialogButton({required this.label, required this.kind, required this.onPressed});

  final String label;
  final _Kind kind;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (bg, fg) = switch (kind) {
      _Kind.primary => (c.textPrimary, c.surface),
      _Kind.secondary => (c.surfaceMuted, c.textPrimary),
      _Kind.destructive => (c.surfaceMuted, c.brand),
    };
    return RucPressScale(
      scale: 0.97,
      child: Material(
        color: bg,
        // 按钮离对话框边缘 Gap.l，圆角跟着让出这一段。
        shape: rucShape(Radii.concentric(Radii.sheet, Gap.l)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          highlightColor: fg.withValues(alpha: kind == _Kind.primary ? 0.16 : 0.08),
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: actionHeight),
            child: Padding(
              // 字号放大、英文变长时换行，按钮跟着长高，不截断。
              padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.s),
              child: Center(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: context.type.button.copyWith(color: fg),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RucDialogRoute<T> extends DialogRoute<T> {
  _RucDialogRoute({
    required super.context,
    required super.builder,
    required super.themes,
    required super.barrierDismissible,
    required super.barrierColor,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  late final CurvedAnimation _fade = CurvedAnimation(
    parent: animation!,
    curve: Motion.pageCurve,
    reverseCurve: Motion.backCurve,
  );

  /// 放大到哪了，0 到 1。
  double _grown = 0;

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Duration get transitionDuration => Motion.page;

  @override
  Duration get reverseTransitionDuration => Motion.exit;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final faded = FadeTransition(opacity: _fade, child: child);
    if (Motion.reduced(context)) return faded;
    return AnimatedBuilder(
      animation: animation,
      // 只有进来的那一程放大。还没放到原大就关上的，停在当时的大小淡出，不跳到原大。
      builder: (context, child) {
        if (animation.status == AnimationStatus.forward) _grown = Motion.pageCurve.transform(animation.value);
        if (animation.isCompleted) _grown = 1;
        return Transform.scale(scale: _enterScale + (1 - _enterScale) * _grown, child: child);
      },
      child: faded,
    );
  }
}

/// 选一天。日历是 Flutter 自带的 [showDatePicker]，样子由主题里的
/// `datePickerTheme` 对到对话框的规矩上；遮罩与两个键的字主题管不到，在这里给：
/// 遮罩取 [RucColors.scrim]，[confirm] 写选完以后的动作（「完成」，后面还要选时间的
/// 写「下一步」），[dismiss] 关掉不选。
Future<DateTime?> showRucDatePicker(
  BuildContext context, {
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  required String confirm,
  required String dismiss,
}) =>
    showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      barrierColor: context.colors.scrim,
      confirmText: confirm,
      cancelText: dismiss,
    );

/// 选一个时刻。与 [showRucDatePicker] 一样：表盘是 Flutter 自带的 [showTimePicker]，
/// 样子在主题的 `timePickerTheme`，遮罩与按钮的字在这里给。
Future<TimeOfDay?> showRucTimePicker(
  BuildContext context, {
  required TimeOfDay initialTime,
  required String confirm,
  required String dismiss,
}) =>
    showTimePicker(
      context: context,
      initialTime: initialTime,
      barrierColor: context.colors.scrim,
      confirmText: confirm,
      cancelText: dismiss,
    );
