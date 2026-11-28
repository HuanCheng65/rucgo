import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'motion.dart';
import 'motion_kit.dart';
import 'tokens.dart';

/// 顶栏一行的高度，不含状态栏。
const barHeight = 52.0;

/// 顶部吸顶层下缘往下拖出的那段渐隐的高度：模糊与底色在这一段里淡到没有，内容
/// 不是被一条直线切开，而是慢慢没进去。
const _fadeTail = 18.0;

/// 页面的骨架。所有可以滚动的页面都用它，一级页（标签页）与二级页同一个组件。
///
/// 内容铺满整屏，一直延伸到状态栏与手势条底下（edge to edge）。顶部是一行常驻的
/// 顶栏：二级页左边是返回键，右边是 [actions]。顶栏下面是本页的大标题，跟着内容
/// 往上滚；滚过一半，顶栏里淡入同一个标题的小号字，标题因此一直在。内容滚到顶栏
/// 底下时，顶栏铺一层由浅到深的渐进模糊，看得出「上面还有东西」，又不挡字。
///
/// [large] 为假时没有大标题，标题始终在顶栏里——给标题本身很长、或者页面要把每
/// 一寸高度让给内容的二级页（网页、登录）。
///
/// [pinned] 吸顶挂在顶栏下面，如搜索框、筛选条、课表的周次条。
///
/// 底部的留白由外层给（[MediaQuery.paddingOf] 的 bottom）：手势条，以及标签页上
/// 悬浮的底栏，都算在里面，页面自己不算。
class RucPage extends StatefulWidget {
  const RucPage({
    super.key,
    required this.title,
    this.large = true,
    this.longTitle = false,
    this.largeTitle,
    this.header,
    this.actions = const [],
    this.pinned,
    this.onRefresh,
    this.controller,
    this.keyboardDismissBehavior,
    this.padding = EdgeInsets.zero,
    this.children,
    this.slivers,
    this.bottomBar,
  }) : assert((children == null) != (slivers == null),
            'children 与 slivers 只能给一个');

  final String title;
  final bool large;

  /// 大标题用小一号的字（[RucTypography.heading]）。给名字动辄二三十个字的页面，
  /// 如办事大厅的事项与申请：用页面标题的字号要占三四行。
  final bool longTitle;

  /// 换掉大标题那一行文字，如「我」页的头像与姓名。[title] 仍是收起后顶栏里的
  /// 那个小标题。
  final Widget? largeTitle;

  /// 大标题下面、跟着大标题一起滚走的内容，如「今天」页的一览、课表的更新时间。
  final Widget? header;

  /// 顶栏右侧的动作，用 [RucBarAction]。大标题展开与收起时都在同一个位置。
  final List<Widget> actions;

  final Widget? pinned;

  /// 给了就能下拉刷新。
  final RefreshCallback? onRefresh;

  final ScrollController? controller;
  final ScrollViewKeyboardDismissBehavior? keyboardDismissBehavior;

  /// 只作用于 [children]。
  final EdgeInsetsGeometry padding;

  final List<Widget>? children;
  final List<Widget>? slivers;

  /// 固定在底部、不跟着滚的一块，如提交按钮。手势条的留白归它，列表里不再留。
  final Widget? bottomBar;

  @override
  State<RucPage> createState() => _RucPageState();
}

class _RucPageState extends State<RucPage> {
  /// 内容往上滚了多少。只记纵向、最外一层的滚动：课表的横向翻周、页面里嵌套的
  /// 横向列表都不算。
  final _offset = ValueNotifier<double>(0);

  /// 大标题那一块实际有多高。小标题在滚过它一半时出现，用实测的高度而不是估计
  /// 值：大标题可能折行，下面还可能挂着 [RucPage.header]。
  final _largeHeight = ValueNotifier<double>(0);

  @override
  void dispose() {
    _offset.dispose();
    _largeHeight.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
      _offset.value = n.metrics.pixels;
      if (n is ScrollEndNotification) _settleTitle(n);
    }
    return false;
  }

  /// 停在大标题收到一半的地方时，就近吸到全展开或全收起。
  ///
  /// 不吸的话，页面会停在大标题半透明、小标题也半透明的样子：两个标题都在，又都
  /// 看不清。只在大标题那一段里吸，往下读正文时停在哪都不动。
  void _settleTitle(ScrollEndNotification n) {
    if (!widget.large) return;
    final h = _largeHeight.value;
    final m = n.metrics;
    final y = m.pixels;
    // 内容不够把大标题整个滚走的页面不吸：吸上去会被弹回来。
    if (h == 0 || y <= 0 || y >= h || m.maxScrollExtent < h) return;
    final position = Scrollable.maybeOf(n.context!)?.position;
    if (position == null) return;
    final to = y < h / 2 ? 0.0 : h;
    // 等这一次滚动收尾再接着动，不在通知回调里换掉正在结束的滚动。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !position.hasPixels || position.pixels != y) return;
      if (Motion.reduced(context)) {
        position.jumpTo(to);
      } else {
        position.animateTo(to, duration: Motion.enter, curve: Motion.enterCurve);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context);
    final hasPinned = widget.pinned != null;
    final children = widget.children;

    Widget scroll = CustomScrollView(
      controller: widget.controller,
      keyboardDismissBehavior: widget.keyboardDismissBehavior,
      physics: widget.onRefresh == null
          ? null
          : const AlwaysScrollableScrollPhysics(),
      slivers: [
        PinnedHeaderSliver(
          child: _TopBar(
            title: widget.title,
            actions: widget.actions,
            offset: _offset,
            // 没有大标题时，小标题从一开始就在。
            largeHeight: widget.large ? _largeHeight : null,
            // 渐隐的尾巴只拖在最下面那一层吸顶的东西上。
            tail: !hasPinned,
          ),
        ),
        if (widget.large)
          SliverToBoxAdapter(
            child: _MeasureHeight(
              onHeight: (h) => _largeHeight.value = h,
              child: _LargeTitle(
                title: widget.title,
                long: widget.longTitle,
                custom: widget.largeTitle,
                header: widget.header,
                offset: _offset,
                height: _largeHeight,
              ),
            ),
          ),
        if (hasPinned)
          PinnedHeaderSliver(
            child: _PinnedRow(
              offset: _offset,
              largeHeight: widget.large ? _largeHeight : null,
              child: widget.pinned!,
            ),
          ),
        if (children != null)
          SliverPadding(
            padding: widget.padding,
            sliver: SliverList.list(children: children),
          )
        else
          ...widget.slivers!,
        if (widget.bottomBar == null)
          SliverToBoxAdapter(child: SizedBox(height: inset.bottom)),
      ],
    );

    if (widget.onRefresh case final onRefresh?) {
      scroll = RefreshIndicator(
        onRefresh: onRefresh,
        edgeOffset: inset.top + barHeight,
        child: scroll,
      );
    }

    Widget page = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: scroll,
    );
    if (widget.bottomBar case final bar?) {
      page = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: page),
          SafeArea(top: false, child: bar),
        ],
      );
    }
    return RucSystemBars(child: page);
  }
}

/// 不滚动的页面（网页、付款码、扫码）的骨架：与 [RucPage] 收起后的样子一样，一行
/// 顶栏加正文。正文从顶栏下面开始，不钻到它底下。
class RucFixedPage extends StatelessWidget {
  const RucFixedPage({
    super.key,
    required this.title,
    this.actions = const [],
    this.pinned,
    required this.body,
  });

  final String title;
  final List<Widget> actions;
  final Widget? pinned;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return RucSystemBars(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _BarRow(title: title, actions: actions),
          ?pinned,
          // 不滚动的正文没有可以钻到手势条底下的内容，底边照旧让开。
          Expanded(child: SafeArea(top: false, child: body)),
        ],
      ),
    );
  }
}

/// 状态栏与导航条的图标颜色跟着主题走。
///
/// 页面不用 [AppBar] 以后，系统栏的样式没有人管了：深色模式下状态栏仍是黑色图标，
/// 压在深色底上看不见。系统栏本身是透明的（见 main），只定图标的深浅。
class RucSystemBars extends StatelessWidget {
  const RucSystemBars({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: child,
    );
  }
}

/// 顶栏上的图标按钮：一颗 40 的液态玻璃圆钮，图标 22，可带一个角标圆点。返回键也
/// 是它。
///
/// 玻璃只用在浮在内容上面的这一层（顶栏按钮、底栏）；列表与卡片保持实色。
class RucBarAction extends StatelessWidget {
  const RucBarAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.badge = false,
    this.busy = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 右上角一个人大红小点，表示这里有生效中的设置（如筛选）。
  final bool badge;

  /// 点下去之后、结果回来之前：图标换成转圈，按钮暂时不能点。转圈与图标同宽同高，
  /// 两种状态之间不跳。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null && !busy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tooltip,
        child: Badge(
          isLabelVisible: badge,
          backgroundColor: c.brand,
          smallSize: 7,
          offset: const Offset(-6, 6),
          child: AnimatedOpacity(
            opacity: onPressed == null ? 0.4 : 1,
            duration: Motion.press,
            curve: Motion.pressCurve,
            child: GlassButton(
              useOwnLayer: true,
              width: 40,
              height: 40,
              iconSize: 22,
              iconColor: c.textPrimary,
              label: tooltip,
              enabled: enabled,
              onTap: onPressed ?? () {},
              icon: RucSwitcher(
                fast: true,
                scale: true,
                alignment: Alignment.center,
                child: busy
                    ? SizedBox.square(
                        key: const ValueKey('busy'),
                        dimension: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: c.textTertiary),
                      )
                    // 换了图标（按周、按天）也在原地交替，不硬切。
                    : Icon(icon,
                        key: ValueKey(icon),
                        size: 22,
                        color: c.textPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.actions,
    required this.offset,
    required this.largeHeight,
    required this.tail,
  });

  final String title;
  final List<Widget> actions;
  final ValueNotifier<double> offset;

  /// 为空表示没有大标题。
  final ValueNotifier<double>? largeHeight;
  final bool tail;

  @override
  Widget build(BuildContext context) {
    final large = largeHeight;
    final scroll = Listenable.merge([offset, ?large]);
    // 滚动的每一帧只重算两个透明度。那一行（返回键、标题、玻璃按钮）只建一次，
    // 作为 child 传进去：每滚一个像素都把几颗玻璃按钮重建一遍是白做的工。
    return ListenableBuilder(
      listenable: offset,
      builder: (context, child) => _Backdrop(
        // 内容一钻到顶栏下面就铺模糊；还没滚动时顶栏是透明的，与页面连成一片。
        opacity: (offset.value / Gap.m).clamp(0.0, 1.0),
        tail: tail,
        child: child!,
      ),
      child: _BarRow(
        title: title,
        actions: actions,
        titleOpacity: large == null
            ? null
            : (
                listenable: scroll,
                value: () => ((offset.value - large.value * 0.45) /
                        (large.value * 0.2))
                    .clamp(0.0, 1.0),
              ),
      ),
    );
  }
}

/// 顶栏的那一行：状态栏的高度，加上 [barHeight] 高的返回键、小标题与动作。
class _BarRow extends StatelessWidget {
  const _BarRow({
    required this.title,
    this.titleOpacity,
    required this.actions,
  });

  final String title;

  /// 小标题此刻的透明度，随滚动变。为空表示一直显示。
  final ({Listenable listenable, double Function() value})? titleOpacity;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final canPop = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    final text = Text(
      title,
      style: context.type.barTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: SizedBox(
        height: barHeight,
        child: Row(
          children: [
            if (canPop)
              Padding(
                padding: const EdgeInsets.only(left: Gap.s, right: Gap.xs),
                child: RucBarAction(
                  icon: Icons.arrow_back,
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => Navigator.maybePop(context),
                ),
              )
            else
              const SizedBox(width: pageInset + Gap.xs),
            Expanded(
              child: switch (titleOpacity) {
                null => text,
                final fade => ListenableBuilder(
                    listenable: fade.listenable,
                    builder: (context, text) {
                      final o = fade.value();
                      // 完全淡出时不放进树里：大标题还在的时候，读屏不该把标题
                      // 念两遍。
                      return o == 0
                          ? const SizedBox.shrink()
                          : Opacity(opacity: o, child: text);
                    },
                    child: text,
                  ),
              },
            ),
            ...actions,
            const SizedBox(width: Gap.s),
          ],
        ),
      ),
    );
  }
}

class _LargeTitle extends StatelessWidget {
  const _LargeTitle({
    required this.title,
    required this.long,
    required this.custom,
    required this.header,
    required this.offset,
    required this.height,
  });

  final String title;
  final bool long;
  final Widget? custom;
  final Widget? header;
  final ValueNotifier<double> offset;
  final ValueNotifier<double> height;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([offset, height]),
      builder: (context, child) {
        final h = height.value;
        // 往上滚时一边走一边淡出；不做字号插值，中文在缩放过程中容易发糊。
        final opacity =
            h == 0 ? 1.0 : (1 - offset.value / (h * 0.6)).clamp(0.0, 1.0);
        return Opacity(opacity: opacity, child: child);
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            pageInset + Gap.xs, Gap.xs, pageInset, Gap.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            custom ??
                Text(title,
                    style:
                        long ? context.type.heading : context.type.pageTitle),
            ?header,
          ],
        ),
      ),
    );
  }
}

class _PinnedRow extends StatelessWidget {
  const _PinnedRow({
    required this.offset,
    required this.largeHeight,
    required this.child,
  });

  final ValueNotifier<double> offset;
  final ValueNotifier<double>? largeHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final large = largeHeight;
    return ListenableBuilder(
      listenable: Listenable.merge([offset, ?large]),
      builder: (context, child) => _Backdrop(
        // 大标题滚完以后，内容才开始钻到这一行底下。
        opacity: ((offset.value - (large?.value ?? 0)) / Gap.m).clamp(0.0, 1.0),
        tail: true,
        child: child!,
      ),
      child: child,
    );
  }
}

/// 吸顶层的底：页面底色由浓到淡，叠几层模糊，越往上越糊。
///
/// 渐进模糊是用几层裁切高度不同的 [BackdropFilter] 叠出来的：最下面那层只糊一点、
/// 一直拖到尾巴末端，越往上的层越糊、越短。比起在一层模糊外面套渐变遮罩，这样在
/// 安卓的渲染后端上都靠得住。
class _Backdrop extends StatelessWidget {
  const _Backdrop({
    required this.opacity,
    required this.tail,
    required this.child,
  });

  final double opacity;
  final bool tail;
  final Widget child;

  static const _layers = [(sigma: 2.0, reach: 1.0), (sigma: 5.0, reach: 0.55), (sigma: 10.0, reach: 0.0)];

  @override
  Widget build(BuildContext context) {
    final bg = context.colors.background;
    final extra = tail ? _fadeTail : 0.0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (opacity > 0)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            bottom: -extra,
            child: IgnorePointer(
              child: Opacity(
                opacity: opacity,
                child: LayoutBuilder(
                  builder: (context, box) {
                    final h = box.maxHeight;
                    // 底色在顶栏本体里保持够浓，压得住状态栏图标后面的内容；到
                    // 尾巴里才淡到零。
                    final solid = h == 0 ? 1.0 : (h - extra) / h;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        for (final layer in _layers)
                          Positioned(
                            left: 0,
                            right: 0,
                            top: 0,
                            bottom: extra * (1 - layer.reach),
                            child: ClipRect(
                              child: BackdropFilter(
                                filter: ImageFilter.blur(
                                    sigmaX: layer.sigma, sigmaY: layer.sigma),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                bg.withValues(alpha: 0.86),
                                bg.withValues(alpha: 0.72),
                                bg.withValues(alpha: 0),
                              ],
                              stops: [0, solid, 1],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        child,
      ],
    );
  }
}

/// 把子组件布局后的高度报上去。
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(
          BuildContext context, _RenderMeasureHeight renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h != _last) {
      _last = h;
      // 布局阶段不能改别人的状态，挪到这一帧画完之后。
      WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
    }
  }
}
