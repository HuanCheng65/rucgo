import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'floating.dart';
import 'motion.dart';
import 'motion_kit.dart';
import 'tokens.dart';

/// 菜单。全应用只有这一种：附着在触发点上（栏上与行尾的「⋯」、长按的某一项），
/// 二至八条短操作，不带说明。需要说明后果的操作不放进来；点了直接做，危险的再接
/// 确认框。
///
/// 标题只在一种场合给：操作针对的是一类东西，而按下去的那一项看不出是哪一类（长按
/// 一张建议卡，改的是「空教室」这一类建议）。标题就是那一类的名字，一行、小字、
/// 次要色，不点。
///
/// 菜单浮在内容上，是玻璃的那一类小件：液态玻璃，从触发点长出来、收回去，用
/// liquid_glass_widgets 的 [GlassMenu]。玻璃的底色取表面色的 78%：菜单常压在学校的
/// 白底网页上，深色主题下默认的深色玻璃透出白底以后成了浅灰，白字读不清，表面色在
/// 深浅两套里都压得住。
///
/// 进出的变形是这个包自己的弹簧，不认 [Motion] 的时长；它自己跟随系统的「减少动态
/// 效果」（[GlassAccessibilityData.reduceMotion]，取的也是 MediaQuery）。

/// 菜单里的一项。[onTap] 为空时这一项不能用：照样列出来，只是淡下去，不藏起来。
///
/// 从几档取值里选一个的菜单（提醒提前量）不配图标，当前那一档 [selected]，行尾打勾。
class RucMenuItem {
  const RucMenuItem({
    this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
    this.selected = false,
  });

  final IconData? icon;
  final String label;
  final VoidCallback? onTap;

  /// 删除、移除这类：字与图标用人大红，放在最后一组。
  final bool destructive;

  final bool selected;
}

/// 长按菜单旁边的一排表情：[current] 是已经点了的那个，[labels] 是读屏念的名字，点了调 [onPick]。
class RucMenuEmojis {
  const RucMenuEmojis({required this.labels, required this.onPick, this.current});

  final Map<String, String> labels;
  final String? current;
  final ValueChanged<String> onPick;
}

/// 菜单宽度。
const _width = 248.0;

/// 菜单离屏幕边缘至少多远：左右与页面内容的边对齐，不越过卡片伸到屏幕边上。
const _screenMargin = EdgeInsets.symmetric(horizontal: pageInset, vertical: Gap.s);

/// 菜单体四周的内边距，取 packages/ 下那份包里改过的值；项目的圆角按它求同心。
const _bodyInset = 4.0;

/// 菜单项高度、组间分隔的高度与项间距，同样照包里的值。估菜单有多高时用。
const _itemHeight = 44.0;
const _dividerHeight = 12.0;
const _rowGap = 2.0;

/// 标题行的高度，取包里 [GlassMenuLabel] 的默认值。
const _headerHeight = 30.0;

List<Widget> _items(BuildContext context, List<List<RucMenuItem>> groups, String? header) {
  final c = context.colors;
  final t = context.type;
  return [
    if (header != null)
      GlassMenuLabel(
        title: header,
        height: _headerHeight,
        style: t.rowMeta.copyWith(color: c.textSecondary),
      ),
    for (final (i, group) in groups.indexed) ...[
      if (i > 0) GlassMenuDivider(height: _dividerHeight, color: c.border),
      for (final item in group)
        GlassMenuItem(
          title: item.label,
          icon: item.icon == null ? null : Icon(item.icon),
          trailing: item.selected ? Icon(Icons.check_rounded, size: 20, color: c.textPrimary) : null,
          semanticsSelected: item.selected,
          iconColor: item.destructive ? c.brand : c.textPrimary,
          titleStyle: t.rowTitle.copyWith(color: item.destructive ? c.brand : c.textPrimary),
          isDestructive: item.destructive,
          enabled: item.onTap != null,
          // 不能用的项包不会调它，但参数非空。
          onTap: item.onTap == null
              ? () {}
              : () {
                  HapticFeedback.selectionClick();
                  item.onTap!();
                },
        ),
    ],
  ];
}

double _estimatedHeight(List<List<RucMenuItem>> groups, {required bool header}) {
  final rows = groups.fold(0, (n, g) => n + g.length);
  return 2 * _bodyInset +
      (header ? _headerHeight + _rowGap : 0) +
      rows * _itemHeight +
      (rows - 1) * _rowGap +
      (groups.length - 1) * (_dividerHeight + _rowGap);
}

/// 挂在一个按钮上的菜单，点按钮打开。
///
/// [triggerBuilder] 画那个按钮，点它时调交过来的 `toggle`。
class RucMenu extends StatefulWidget implements RucBarItem {
  const RucMenu({
    super.key,
    required this.groups,
    required this.semanticLabel,
    required this.triggerBuilder,
    this.alignment = GlassMenuAlignment.none,
    this.header,
  });

  /// 按用途分好的组，组间一条分隔。
  final List<List<RucMenuItem>> groups;

  /// 标题：这些操作针对的那一类的名字。多数菜单不给。
  final String? header;

  /// 打开的菜单叫什么，读屏用。
  final String semanticLabel;
  final Widget Function(BuildContext context, VoidCallback toggle) triggerBuilder;

  /// 菜单从按钮的哪个角长出来。默认按按钮在屏幕上的位置自己定。
  final GlassMenuAlignment alignment;

  @override
  State<RucMenu> createState() => _RucMenuState();
}

class _RucMenuState extends State<RucMenu> with _BackCloses {
  @override
  final menu = GlassMenuController();

  @override
  Widget build(BuildContext context) => closesOnBack(GlassMenu(
        controller: menu,
        onClose: unwatchBack,
        settings: _glass(context),
        // 按钮在共用的玻璃里时，菜单从它那一点长出来，不在玻璃上再叠一颗圆钮。
        morphFromZero: RucGlassGroup.contains(context),
        menuSemanticLabel: widget.semanticLabel,
        menuAlignment: widget.alignment,
        menuWidth: _width,
        menuBorderRadius: Radii.control,
        itemBorderRadius: Radii.concentric(Radii.control, _bodyInset),
        autoAdjustToScreen: true,
        menuPadding: _screenMargin,
        triggerBuilder: (context, toggle) => widget.triggerBuilder(context, () {
          toggle();
          if (menu.isOpen) watchBack();
        }),
        items: _items(context, widget.groups, widget.header),
      ));
}

/// 菜单开着时，返回键先关菜单。
///
/// 包把菜单画在 OverlayPortal 里，不在路由栈上；不接住的话，返回键会越过菜单直接
/// 退出这一页（在标签页上就是退出 App）。用 [PopScope] 而不是 LocalHistoryEntry：
/// 开了预测性返回后，只有 PopScope 会把「这一下返回由 App 处理」告诉系统。
mixin _BackCloses<T extends StatefulWidget> on State<T> {
  GlassMenuController get menu;
  bool _menuOpen = false;

  void watchBack() {
    if (!_menuOpen) setState(() => _menuOpen = true);
  }

  void unwatchBack() {
    if (_menuOpen && mounted) setState(() => _menuOpen = false);
  }

  Widget closesOnBack(Widget child) => PopScope(
        canPop: !_menuOpen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) menu.close();
        },
        child: child,
      );
}

LiquidGlassSettings _glass(BuildContext context) => rucReduceTransparency(context)
    ? LiquidGlassSettings(glassColor: context.colors.surface, blur: 0)
    : LiquidGlassSettings(
        glassColor: context.colors.surface.withValues(alpha: 0.78),
        blur: 12,
      );

/// 长按某一项打开的菜单：被按的那一项放大，同一页上其余的变淡，菜单贴着它的下沿
/// 展开；下面放不下时翻到上沿。
///
/// 「其余的变淡」要知道同一页上还有谁，所以这些项要放在同一个 [RucMenuFocus] 底下。
///
/// [builder] 画这一项，长按时调交过来的 `open`（通常接在 InkWell 的 onLongPress 上，
/// 长按的触感由它给）。[groups] 在长按的那一刻才取：菜单项常取决于此刻的状态（已经
/// 固定过没有），不必为一个还没打开的菜单在每次重建时去读。
class RucLongPressMenu extends StatefulWidget {
  const RucLongPressMenu({
    super.key,
    required this.groups,
    required this.semanticLabel,
    required this.builder,
    this.header,
    this.emojis,
    this.alignEnd = false,
  });

  final List<List<RucMenuItem>> Function() groups;

  /// 菜单与这一项之间另放一排表情。
  final RucMenuEmojis? emojis;

  /// 与这一项的右边对齐：靠右排的项用。
  final bool alignEnd;

  /// 标题，见 [RucMenu.header]。
  final String? header;
  final String semanticLabel;
  final Widget Function(BuildContext context, VoidCallback open) builder;

  @override
  State<RucLongPressMenu> createState() => _RucLongPressMenuState();
}

/// 被按的那一项放大到多少，宽的最多宽出 [_liftWidth]。
const _lift = 1.06;
const _liftWidth = 10.0;

/// 其余各项淡到多少。
const _dimmed = 0.35;

class _RucLongPressMenuState extends State<RucLongPressMenu> with _BackCloses, SingleTickerProviderStateMixin {
  @override
  final menu = GlassMenuController();
  final _emojis = OverlayPortalController();
  late final AnimationController _shown;
  Offset _emojisAt = Offset.zero;

  /// 菜单离这一项的边多远：有一排表情时让出它，整块放不下时往这一项里收。
  double _gap = Gap.s;
  bool _above = false;
  double _scale = _lift;
  List<List<RucMenuItem>> _groups = const [];
  ValueNotifier<Object?>? _focus;

  // 不在 dispose 里清 [_focus]：包在调完菜单项的操作后，同一个调用里就关菜单、调
  // onClose；操作若把这一项拿掉（移除），那要等到下一帧重建，此时早已清过。

  @override
  void initState() {
    super.initState();
    _shown = AnimationController(vsync: this, duration: Motion.enter, reverseDuration: Motion.exit);
  }

  @override
  void dispose() {
    _shown.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _focus = RucMenuFocus.of(context);
  }

  void _open() {
    final box = context.findRenderObject()! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final media = MediaQuery.of(context);
    final groups = widget.groups();
    final row = widget.emojis == null ? 0.0 : _emojisHeight + Gap.s;
    final height = _estimatedHeight(groups, header: widget.header != null) + Gap.s + row;
    final below = media.size.height - media.padding.bottom - rect.bottom;
    final above = rect.top - media.padding.top;
    setState(() {
      _groups = groups;
      _scale = math.min(_lift, 1 + _liftWidth / rect.width);
      _above = below < height && above > below;
      final short = row == 0 ? 0.0 : math.max(0, height + Gap.s - (_above ? above : below));
      _gap = Gap.s + row - short;
      final width = widget.emojis == null ? 0.0 : _emojisWidth(widget.emojis!);
      _emojisAt = Offset(
        (widget.alignEnd ? rect.right - width : rect.left).clamp(pageInset, math.max(pageInset, media.size.width - pageInset - width)),
        _above ? rect.top - Gap.s - _emojisHeight + short : rect.bottom + Gap.s - short,
      );
    });
    _focus!.value = this;
    // 菜单项与锚点（上沿还是下沿）要等这一帧建好，菜单才量得到。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      menu.open();
      watchBack();
      if (widget.emojis != null) {
        // 后显示的在上面，点得到。
        _emojis.show();
        _shown.forward(from: Motion.reduced(context) ? 1 : 0);
      }
    });
  }

  void _closed() {
    unwatchBack();
    if (_emojis.isShowing) {
      unawaited(_shown.reverse().whenComplete(() {
        if (mounted && _shown.isDismissed) _emojis.hide();
      }));
    }
    if (_focus!.value == this) _focus!.value = null;
  }

  Widget _row(BuildContext context) {
    final emojis = widget.emojis!;
    return Positioned(
      left: _emojisAt.dx,
      top: _emojisAt.dy,
      child: FadeTransition(
        opacity: _shown,
        child: ScaleTransition(
          scale: _shown.drive(Tween(begin: 0.9, end: 1.0).chain(CurveTween(curve: Motion.enterCurve))),
          alignment: _above ? Alignment.bottomLeft : Alignment.topLeft,
          child: _EmojiRow(
            emojis: emojis,
            onPick: (emoji) {
              HapticFeedback.selectionClick();
              menu.close();
              emojis.onPick(emoji);
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.press);
    return closesOnBack(OverlayPortal(
      controller: _emojis,
      overlayChildBuilder: (_) => widget.emojis == null ? const SizedBox.shrink() : _row(context),
      child: ValueListenableBuilder<Object?>(
      valueListenable: _focus!,
      builder: (context, focused, child) => Stack(
        // 这一项照旧占满父级给的宽度：默认的 loose 会把它缩到内容宽、靠左放。
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          AnimatedOpacity(
            opacity: focused == null || focused == this ? 1 : _dimmed,
            duration: Motion.enter,
            curve: Motion.enterCurve,
            child: AnimatedScale(
              scale: focused == this ? _scale : 1,
              duration: duration,
              curve: Motion.pressCurve,
              child: child,
            ),
          ),
          // 菜单从一个看不见的点长出来：贴在这一项的左下角（或左上角），离它一个
          // Gap.s。整项当触发点的话，包会按整行的大小画起始的那团玻璃。
          Positioned(
            left: widget.alignEnd ? null : 0,
            right: widget.alignEnd ? 0 : null,
            top: _above ? -_gap : null,
            bottom: _above ? null : -_gap,
            child: GlassMenu(
              controller: menu,
              morphFromZero: true,
              onClose: _closed,
              settings: _glass(context),
              menuSemanticLabel: widget.semanticLabel,
              menuAlignment: switch ((_above, widget.alignEnd)) {
                (false, false) => GlassMenuAlignment.topLeft,
                (false, true) => GlassMenuAlignment.topRight,
                (true, false) => GlassMenuAlignment.bottomLeft,
                (true, true) => GlassMenuAlignment.bottomRight,
              },
              menuWidth: _width,
              menuBorderRadius: Radii.control,
              itemBorderRadius: Radii.concentric(Radii.control, _bodyInset),
              autoAdjustToScreen: true,
              menuPadding: _screenMargin,
              trigger: const SizedBox.shrink(),
              items: _items(context, _groups, widget.header),
            ),
          ),
        ],
      ),
      child: widget.builder(context, _open),
      ),
    ));
  }
}

const _emojiSize = 48.0;
const _emojisHeight = _emojiSize + 2 * _bodyInset;
double _emojisWidth(RucMenuEmojis emojis) => emojis.labels.length * _emojiSize + 2 * _bodyInset;

class _EmojiRow extends StatelessWidget {
  const _EmojiRow({required this.emojis, required this.onPick});

  final RucMenuEmojis emojis;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) => GlassContainer(
        useOwnLayer: true,
        settings: _glass(context),
        quality: GlassQuality.standard,
        width: _emojisWidth(emojis),
        height: _emojisHeight,
        shape: const LiquidRoundedSuperellipse(borderRadius: _emojisHeight / 2),
        child: Padding(
          padding: const EdgeInsets.all(_bodyInset),
          child: Row(
            children: [
              for (final MapEntry(key: emoji, value: label) in emojis.labels.entries)
                Semantics(
                  button: true,
                  label: label,
                  selected: emoji == emojis.current,
                  excludeSemantics: true,
                  onTap: () => onPick(emoji),
                  child: RucPressScale(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onPick(emoji),
                      child: Container(
                        width: _emojiSize,
                        height: _emojiSize,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: emoji == emojis.current ? context.colors.surfaceMuted : null,
                        ),
                        child: Text(emoji, style: const TextStyle(fontSize: 25, height: 1), textScaler: TextScaler.noScaling),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
}

/// 同一页上长按不出菜单的项：别的项菜单开着时跟着变淡，与 [RucLongPressMenu]
/// 的其余各项一样。
class RucMenuBystander extends StatelessWidget {
  const RucMenuBystander({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Object?>(
        valueListenable: RucMenuFocus.of(context),
        builder: (context, focused, child) => AnimatedOpacity(
          opacity: focused == null ? 1 : _dimmed,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: child,
        ),
        child: child,
      );
}

/// 一页上可以长按出菜单的那些项共用的状态：此刻哪一项的菜单开着。
class RucMenuFocus extends StatefulWidget {
  const RucMenuFocus({super.key, required this.child});

  final Widget child;

  static ValueNotifier<Object?> of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_FocusScope>();
    if (scope == null) {
      throw FlutterError('RucLongPressMenu 要放在 RucMenuFocus 底下：长按时其余各项变淡，'
          '要知道同一页上还有谁。');
    }
    return scope.focus;
  }

  @override
  State<RucMenuFocus> createState() => _RucMenuFocusState();
}

class _RucMenuFocusState extends State<RucMenuFocus> {
  final _focus = ValueNotifier<Object?>(null);

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _FocusScope(focus: _focus, child: widget.child);
}

class _FocusScope extends InheritedWidget {
  const _FocusScope({required this.focus, required super.child});

  final ValueNotifier<Object?> focus;

  @override
  bool updateShouldNotify(_FocusScope old) => focus != old.focus;
}
