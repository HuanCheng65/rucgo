import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'motion.dart';
import 'tokens.dart';

/// 底部面板。用于从一组里选、填几项、看一条详情，以及需要上下文（链接地址）的操作
/// 列表；只有两三条、不需要上下文的操作用菜单。
///
/// **悬浮、实色。**面板离屏幕左右各 [floatGap]，下缘与悬浮底栏落在同一条线上（安全区
/// 之上 [floatGap]；键盘弹起时在键盘之上），四角 [Radii.sheet]。与悬浮底栏、浏览器浮窗
/// 同一种语言；它避开屏幕圆角，不必与之同心。底色一律 [RucColors.surface]，与页面
/// 靠遮罩（[RucColors.scrim]）分开，不加阴影。最高到屏高的 90%，内容自己滚。
///
/// **统一的骨架**见 [RucSheetFrame]：把手、标题行、内容、需要时一个整宽主按钮。不加
/// 关闭按钮：下拉、点遮罩、返回都能关。
///
/// 弹出面板属于页面与层级转场：进来取 [Motion.page] / [Motion.pageCurve]，收起比进来
/// 快，取 [Motion.exit]。面板只能滑进来、不能改成淡入，所以减少动态效果时直接出现、
/// 直接消失。

/// 弹出底部面板。全应用的底部面板都从这里弹。
///
/// [enableDrag] 为假的（交费中途、要逐条确认的须知）不能拖下去关，也就不画把手。
/// [isDismissible] 为假时点遮罩不关。
///
/// [locked] 给中途一段时间关不得的面板（下载更新中）：为真时拖不走、点遮罩与返回都
/// 不关，把手淡去；变回假又照常。
///
/// 安全区、键盘都由这里让出，[builder] 建的内容不必再包 SafeArea、不必再垫键盘高度：
/// 交到内容手里的 MediaQuery 已经去掉了这两样。
Future<T?> showRucSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isDismissible = true,
  bool enableDrag = true,
  ValueListenable<bool>? locked,
}) =>
    Navigator.of(context).push(rucSheetRoute<T>(
      context: context,
      builder: builder,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      locked: locked,
    ));

/// [showRucSheet] 压的那条路由。要自己拿着路由（照状态收起面板）的用它。
ModalBottomSheetRoute<T> rucSheetRoute<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isDismissible = true,
  bool enableDrag = true,
  ValueListenable<bool>? locked,
}) {
  final localizations = MaterialLocalizations.of(context);
  return ModalBottomSheetRoute<T>(
    capturedThemes: InheritedTheme.capture(from: context, to: Navigator.of(context).context),
    // 高度由 [_FloatingSheet] 自己封顶在 90%，不用 Material 的 9/16。
    isScrollControlled: true,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierLabel: localizations.scrimLabel,
    barrierOnTapHint: localizations.scrimOnTapHint(localizations.bottomSheetLabel),
    modalBarrierColor: context.colors.scrim,
    sheetAnimationStyle: Motion.reduced(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: Motion.page,
            reverseDuration: Motion.exit,
            curve: Motion.pageCurve,
          ),
    builder: (sheet) => _FloatingSheet(
      handle: enableDrag,
      locked: locked ?? const _Unlocked(),
      child: builder(sheet),
    ),
  );
}

/// 面板最高占屏高多少。
const _maxHeightFactor = 0.9;

class _Unlocked implements ValueListenable<bool> {
  const _Unlocked();

  @override
  bool get value => false;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

class _FloatingSheet extends StatelessWidget {
  const _FloatingSheet({required this.handle, required this.locked, required this.child});

  final bool handle;
  final ValueListenable<bool> locked;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // 键盘弹起时 padding.bottom 已经是零（被键盘盖住了），两样相加即是要让出的。
    final bottom = media.padding.bottom + media.viewInsets.bottom + floatGap;
    final maxHeight = [
      media.size.height * _maxHeightFactor,
      media.size.height - media.padding.top - bottom - floatGap,
    ].reduce((a, b) => a < b ? a : b);
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxSheetWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(floatGap, 0, floatGap, bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Material(
              color: context.colors.surface,
              shape: rucShape(Radii.sheet),
              clipBehavior: Clip.antiAlias,
              child: MediaQuery(
                data: media
                    .removePadding(removeTop: true, removeBottom: true)
                    .removeViewInsets(removeBottom: true),
                child: ValueListenableBuilder(
                  valueListenable: locked,
                  builder: (context, locked, column) => PopScope(
                    canPop: !locked,
                    // 面板的拖动手势在外面一层，这里抢先接住竖直拖动，它就拖不走。
                    child: GestureDetector(
                      onVerticalDragStart: locked ? (_) {} : null,
                      child: column,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (handle)
                        ValueListenableBuilder(
                          valueListenable: locked,
                          builder: (context, locked, handle) => AnimatedOpacity(
                            opacity: locked ? 0 : 1,
                            duration: locked ? Motion.exit : Motion.enter,
                            curve: locked ? Motion.exitCurve : Motion.enterCurve,
                            child: handle,
                          ),
                          child: const _Handle(),
                        ),
                      Flexible(child: child),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 把手：说明这块能往下拖。
class _Handle extends StatelessWidget {
  const _Handle();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: Gap.s),
        child: Center(
          child: Container(
            width: 36,
            height: 5,
            decoration: ShapeDecoration(color: context.colors.border, shape: const StadiumBorder()),
          ),
        ),
      );
}

/// 面板的骨架：标题行、内容、需要时一个整宽主按钮。
///
/// - 标题行：[title] 用 heading，右侧至多一个文字动作 [trailing]（如「重置」）。要带
///   上下文的（长按链接时的标题与地址）用 [header] 代替标题行。
/// - 内容：[children] 排成一列，超出时自己滚；成块的选项用 [RucSheetGroup] 与
///   [RucSheetOption]。自己会滚的内容（长列表、带搜索框的）给 [body]，二者给其一。
/// - [action]：整宽的主按钮，多选与筛选的「完成」、填完以后的「确认」。单选不要它：
///   点了即选中、即关闭。
class RucSheetFrame extends StatelessWidget {
  const RucSheetFrame({
    super.key,
    this.title,
    this.titleSuffix,
    this.back,
    this.trailing,
    this.note,
    this.header,
    this.children,
    this.body,
    this.action,
  })  : assert((children == null) != (body == null), 'children 与 body 给其一'),
        assert(title == null || header == null, 'title 与 header 给其一'),
        assert(trailing == null || title != null, 'trailing 跟在标题后面');

  final String? title;

  /// 接在标题后面、与它基线对齐的一段（新版本的版本号）。
  final InlineSpan? titleSuffix;

  /// 面板里分两层（更新内容的一项）时，标题左边的返回键。[shown] 变时滑出、收起。
  final ({bool shown, VoidCallback onTap})? back;

  final ({String label, VoidCallback? onTap})? trailing;

  /// 标题行右端的一小段字（过程一共用了几秒），与标题基线对齐。
  final String? note;
  final Widget? header;
  final List<Widget>? children;
  final Widget? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final title = this.title;
    final back = this.back;
    final trailing = this.trailing;
    final header = this.header;
    final action = this.action;
    final top = title != null || header != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
                back == null ? Gap.xl : 0, Gap.l, trailing == null ? Gap.xl : Gap.s, Gap.m),
            child: Row(
              crossAxisAlignment: note == null ? CrossAxisAlignment.center : CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                if (back != null) _SheetBack(shown: back.shown, onTap: back.onTap),
                Expanded(
                  child: Text.rich(
                    TextSpan(text: title, children: [?titleSuffix]),
                    style: t.heading,
                  ),
                ),
                if (note case final note?)
                  Text(note,
                      style: t.label.copyWith(
                          fontWeight: FontWeight.w400,
                          color: c.textTertiary,
                          fontFeatures: const [FontFeature.tabularFigures()])),
                if (trailing != null)
                  TextButton(
                    onPressed: trailing.onTap,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(horizontal: Gap.m),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(trailing.label,
                        style: t.button.copyWith(color: c.textSecondary)),
                  ),
              ],
            ),
          ),
        if (header != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.xl, Gap.m),
            child: header,
          ),
        Flexible(
          child: body ??
              ListView(
                shrinkWrap: true,
                padding: EdgeInsets.fromLTRB(
                    Gap.m, top ? 0 : Gap.l, Gap.m, action == null ? Gap.xs : 0),
                children: children!,
              ),
        ),
        if (action != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, Gap.l),
            child: action,
          ),
      ],
    );
  }
}

/// 标题左边的返回键。收着时只占标题本来的左边距。
class _SheetBack extends StatelessWidget {
  const _SheetBack({required this.shown, required this.onTap});

  final bool shown;
  final VoidCallback onTap;

  static const _width = 48.0;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: Motion.of(context, Motion.enter),
        curve: Motion.enterCurve,
        width: shown ? _width : Gap.xl,
        height: 44,
        clipBehavior: Clip.hardEdge,
        decoration: const BoxDecoration(),
        child: OverflowBox(
          alignment: Alignment.centerRight,
          minWidth: _width,
          maxWidth: _width,
          child: IgnorePointer(
            ignoring: !shown,
            child: ExcludeSemantics(
              excluding: !shown,
              child: AnimatedOpacity(
                opacity: shown ? 1 : 0,
                duration: Motion.of(context, shown ? Motion.enter : Motion.exit),
                child: IconButton(
                  onPressed: onTap,
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  icon: Icon(Icons.arrow_back_rounded, size: 22, color: context.colors.textPrimary),
                ),
              ),
            ),
          ),
        ),
      );
}

/// 面板里成块的一组选项：浅灰底，行间一条发丝线。[label] 是这一组的名字，写在块上面。
class RucSheetGroup extends StatelessWidget {
  const RucSheetGroup({super.key, this.label, required this.children});

  final String? label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (label != null)
            Padding(
              padding: const EdgeInsets.all(Gap.s),
              child: Text(label, style: context.type.label),
            ),
          Material(
            color: context.colors.surfaceMuted,
            // 块离面板边缘 Gap.m，圆角跟着让出这一段。
            shape: rucShape(Radii.concentric(Radii.sheet, Gap.m)),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, child) in children.indexed) ...[
                  if (i > 0) const Divider(),
                  child,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 面板里的一个选项：一行 52 高。
///
/// [selected] 的那一项字用 600、行尾一个勾；[value] 是这一项当前的取值（筛选的「全部」），
/// 灰字靠右；[chevron] 说明点了进下一层，这时 [selected] 只加粗、不打勾（选中的是下一层
/// 里的某一项，不是这一行本身）。[trailing] 放开关这类自带交互的东西。
class RucSheetOption extends StatelessWidget {
  const RucSheetOption({
    super.key,
    required this.label,
    this.meta,
    this.icon,
    this.leading,
    this.value,
    this.selected = false,
    this.chevron = false,
    this.trailing,
    this.onTap,
  });

  final String label;
  final String? meta;
  final IconData? icon;

  /// 行首自己画的东西（邮箱的彩色图标），与 [icon] 二选一。
  final Widget? leading;
  final String? value;
  final bool selected;
  final bool chevron;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// 一行的最小高度。
  static const height = 52.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final meta = this.meta;
    final value = this.value;
    final icon = this.icon;
    return Semantics(
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: height),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
            child: Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 22, color: c.textPrimary),
                  const SizedBox(width: Gap.m),
                ],
                if (leading case final Widget leading) ...[
                  leading,
                  const SizedBox(width: Gap.m),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 选中项与按钮同一档字重：能点、而且是此刻选着的那个。
                      Text(label,
                          style: selected
                              ? t.rowTitle.copyWith(fontWeight: t.button.fontWeight)
                              : t.rowTitle),
                      if (meta != null) ...[
                        const SizedBox(height: 2),
                        Text(meta, style: t.rowMeta),
                      ],
                    ],
                  ),
                ),
                // 取值占一半、靠右对齐；可能很长（部门全称），截断在行尾。
                if (value != null) ...[
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Text(value,
                        style: t.body,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end),
                  ),
                ],
                if (chevron) ...[
                  const SizedBox(width: Gap.xs),
                  Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
                ],
                if (selected && !chevron) ...[
                  const SizedBox(width: Gap.m),
                  Icon(Icons.check_rounded, size: 22, color: c.textPrimary),
                ],
                if (trailing case final Widget trailing) ...[
                  const SizedBox(width: Gap.m),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 长清单里的一项：连着的几项合成一块 [RucSheetGroup] 的样子，只有第一项与最后一项
/// 带圆角，项间一条发丝线。
///
/// 一百多个部门、几百个国家这样的清单用它逐项包一层，仍然能交给 `ListView.builder`
/// 按需建行；整块包进 [RucSheetGroup] 就得一次建完。
class RucSheetGroupItem extends StatelessWidget {
  const RucSheetGroupItem({
    super.key,
    required this.first,
    required this.last,
    required this.child,
  });

  final bool first;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final r = Radius.circular(Radii.concentric(Radii.sheet, Gap.m));
    return Material(
      color: context.colors.surfaceMuted,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(
          top: first ? r : Radius.zero,
          bottom: last ? r : Radius.zero,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!first) const Divider(),
          child,
        ],
      ),
    );
  }
}

/// 详情面板（一门课、一笔收入）里的一项：名字在左、取值在右，取值长了就在自己那一栏
/// 里换行。连着的几项放进一块 [RucSheetGroup]，与选项同一种块，但不能点。
///
/// 名字一栏定宽，几行的取值才对得齐；取值默认用 rowTitle，钱数给 [valueStyle]。
class RucSheetFact extends StatelessWidget {
  const RucSheetFact({super.key, required this.label, required this.value, this.valueStyle});

  final String label;
  final String value;
  final TextStyle? valueStyle;

  /// 名字一栏多宽：放得下「星期一 第1-2节」，再长就换行。
  static const labelWidth = 112.0;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return MergeSemantics(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: RucSheetOption.height),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              SizedBox(width: labelWidth, child: Text(label, style: t.rowMeta)),
              const SizedBox(width: Gap.m),
              Expanded(child: Text(value, style: valueStyle ?? t.rowTitle)),
            ],
          ),
        ),
      ),
    );
  }
}
