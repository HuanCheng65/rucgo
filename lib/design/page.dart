import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../debug/render_switches.dart';
import 'components.dart';
import 'floating.dart';
import 'motion.dart';
import 'motion_kit.dart';
import 'tokens.dart';

/// 顶栏一行的高度，不含状态栏。
const barHeight = 52.0;

/// 顶部吸顶层下缘往下拖出的那段渐隐的高度：模糊与底色在这一段里淡到没有，内容
/// 不是被一条直线切开，而是慢慢没进去。
const _fadeTail = 24.0;

/// 页面的骨架。所有可以滚动的页面都用它，一级页（标签页）与二级页同一个组件。
///
/// 内容铺满整屏，一直延伸到状态栏与手势条底下（edge to edge）。顶部是一行常驻的
/// 顶栏：二级页左边是返回键，右边是 [actions]。顶栏下面是本页的大标题，跟着内容
/// 往上滚；滚过一半，顶栏里淡入同一个标题的小号字，标题因此一直在。内容滚到顶栏
/// 底下时，顶栏铺一层由浅到深的渐进模糊，看得出「上面还有东西」，又不挡字。
///
/// [large] 为假时没有大标题，标题始终在顶栏里——给标题本身很长、或者页面要把每
/// 一寸高度让给内容的二级页（登录）。
///
/// [pinned] 吸顶挂在顶栏下面，如搜索框、筛选条、日程页的上午、下午、晚上。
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
    this.titleLeading,
    this.header,
    this.actions = const [],
    this.pinned,
    this.onRefresh,
    this.controller,
    this.keyboardDismissBehavior,
    this.padding = EdgeInsets.zero,
    this.children,
    this.slivers,
    this.scroller,
    this.scrollerTitleHeight,
    this.bottomBar,
    this.mode,
    this.barChild,
    this.keepBar = false,
    this.color,
  })  : assert((children != null ? 1 : 0) + (slivers != null ? 1 : 0) + (scroller != null ? 1 : 0) == 1,
            'children、slivers、scroller 只能给一个'),
        assert(scroller == null || !large || scrollerTitleHeight != null, '自己滚的内容要说大标题有多高');

  final String title;
  final bool large;

  /// 大标题用小一号的字（[RucTypography.heading]）。给名字动辄二三十个字的页面，
  /// 如办事大厅的事项与申请：用页面标题的字号要占三四行。
  final bool longTitle;

  /// 换掉大标题那一行文字，如账号页的头像与姓名。[title] 仍是收起后顶栏里的
  /// 那个小标题。
  final Widget? largeTitle;

  /// 收起后顶栏小标题前面的一小块，如助手页的 Remi。默认没有。
  final Widget? titleLeading;

  /// 大标题下面、跟着大标题一起滚走的内容，如「今天」页日期下那一行、课表的更新时间。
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

  /// 自己滚的一整块，代替列表，如公告正文的网页。铺满整屏，给顶栏与手势条的留白由它自己留；
  /// 滚动时发 [ScrollUpdateNotification] 与 [ScrollEndNotification]，顶栏才跟着让开。
  final Widget? scroller;

  /// [scroller] 里自己画了大标题时，它连同上下留白的高度。顶栏的小标题在它滚走以后才出来。
  final ValueListenable<double>? scrollerTitleHeight;

  /// 固定在底部、不跟着滚的一块，如提交按钮。手势条的留白归它，列表里不再留。
  final Widget? bottomBar;

  /// 给了就临时换掉顶栏：左边是关闭，标题换成它的，如多选时的「已选择 2 封」。大标题照旧。
  final RucPageMode? mode;

  /// 占住顶栏里标题的位置，如搜索页的输入框。
  final Widget? barChild;

  /// 顶栏一直在，不跟着滚动让开：一进来就停在最底下的页面，让开了就看不到右侧的动作。
  final bool keepBar;

  /// 整页的底色，默认是 [RucColors.background]。
  final Color? color;

  @override
  State<RucPage> createState() => _RucPageState();
}

extension ScrollFromTop on ScrollMetrics {
  /// 离内容顶端多远。日程页从今天往两头排，零点在中间，[pixels] 不等于它。
  double get fromTop => pixels - minScrollExtent;
}

/// 标签页的滚动控制器。再点一次当前标签时默认回到顶部，页面可以改成去别处（[home]），
/// 如日程页回到今天。
class TabScrollController extends ScrollController {
  VoidCallback? home;
}

/// 顶栏临时换成的样子，见 [RucPage.mode]。
class RucPageMode {
  const RucPageMode({required this.title, required this.onClose, this.actions = const []});

  final String title;
  final VoidCallback onClose;
  final List<Widget> actions;
}

class _RucPageState extends State<RucPage> with SingleTickerProviderStateMixin {
  double _scrollY = 0;
  double _largeH = 0;
  double _pinnedH = 0;

  /// [RucPage.bottomBar] 那一块，提示条停在它上方，见 [snackFloors]。
  final _floor = GlobalKey();

  /// [RucPage.pinned] 那一行实际有多高，列表里要给它留出同样高的一段。
  final _pinnedHeight = ValueNotifier<double>(0);

  /// 衍生自滚动偏移与标题高度的钳位状态：滚过标题区之后数值稳定，避免每滚一像素就
  /// 重建顶栏、渐进模糊与吸顶行。
  late final _largeOpacity = ValueNotifier<double>(1);
  late final _titleOpacity = ValueNotifier<double>(widget.large ? 0 : 1);
  final _pinnedDrop = ValueNotifier<double>(0);
  final _chrome = ValueNotifier<({double t, bool stuck, double pinnedH})>(
    (t: 0, stuck: false, pinnedH: 0),
  );

  /// 顶栏此刻往上让开了多少，0 到 [barHeight]。
  late final _bar = ScrollFollower(vsync: this, extent: barHeight);

  @override
  void initState() {
    super.initState();
    widget.scrollerTitleHeight?.addListener(_onScrollerTitle);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bar.reduced = Motion.reduced(context);
  }

  void _onScrollerTitle() => _onLargeHeight(widget.scrollerTitleHeight!.value);

  @override
  void didUpdateWidget(RucPage old) {
    super.didUpdateWidget(old);
    if (old.scrollerTitleHeight != widget.scrollerTitleHeight) {
      old.scrollerTitleHeight?.removeListener(_onScrollerTitle);
      widget.scrollerTitleHeight?.addListener(_onScrollerTitle);
    }
    if (old.large != widget.large || (old.pinned != null) != (widget.pinned != null)) {
      _syncScroll();
    }
    // 换成临时的顶栏（多选）时，让开了的顶栏先回来，不是凭空出现。
    if (old.mode == null && widget.mode != null) _bar.show();
  }

  @override
  void dispose() {
    widget.scrollerTitleHeight?.removeListener(_onScrollerTitle);
    _pinnedHeight.dispose();
    _largeOpacity.dispose();
    _titleOpacity.dispose();
    _pinnedDrop.dispose();
    _chrome.dispose();
    _bar.dispose();
    super.dispose();
  }

  void _syncScroll() {
    final y = _scrollY;
    final h = _largeH;
    if (widget.large) {
      _largeOpacity.value = h == 0 ? 1.0 : (1 - y / (h * 0.4)).clamp(0.0, 1.0);
      _titleOpacity.value = h == 0
          ? 0.0
          : ((y - h * 0.7) / (h * 0.25)).clamp(0.0, 1.0);
    } else {
      _largeOpacity.value = 1.0;
      _titleOpacity.value = 1.0;
    }
    _pinnedDrop.value = widget.large ? math.max(0.0, h - y) : 0.0;
    final t = (y / Gap.m).clamp(0.0, 1.0);
    final stuck = widget.pinned != null && y >= (widget.large ? h : 0.0);
    _chrome.value = (t: t, stuck: stuck, pinnedH: _pinnedH);
  }

  void _onLargeHeight(double h) {
    if (_largeH == h) return;
    _largeH = h;
    _syncScroll();
  }

  void _onPinnedHeight(double h) {
    if (_pinnedH == h) return;
    _pinnedH = h;
    _pinnedHeight.value = h;
    _syncScroll();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final y = n.metrics.fromTop;
    if (y != _scrollY) {
      _scrollY = y;
      // 内容变了高度时，这个通知在排版途中发来，那时不能重建。
      if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        SchedulerBinding.instance.addPostFrameCallback((_) => mounted ? _syncScroll() : null);
      } else {
        _syncScroll();
      }
    }
    if (widget.keepBar || widget.mode != null) return false;
    // 大标题还看得见时顶栏不让开：返回键与右侧的动作都在这一行上。大标题滚完以后
    // 才开始跟着内容走，回到大标题那一段时顶栏也跟着完全回来。
    final room = widget.large ? y - _largeH : y;
    switch (n) {
      case ScrollUpdateNotification(:final scrollDelta?):
        _bar.follow(scrollDelta, room: room);
      case ScrollEndNotification():
        _bar.settle(room: room);
      default:
    }
    return false;
  }

  /// 内容变短、位置被推回来时没有滚动通知，标题与顶栏要跟着回来，不然大标题一直是隐的。
  bool _onMetrics(ScrollMetricsNotification n) {
    final y = n.metrics.fromTop;
    if (n.depth != 0 || n.metrics.axis != Axis.vertical || y == _scrollY) return false;
    _scrollY = y;
    _syncScroll();
    if ((widget.large ? y - _largeH : y) < barHeight) _bar.show();
    return false;
  }

  /// 停在大标题收到一半的地方时，就近吸到全展开或全收起。
  ///
  /// 不吸的话，页面会停在大标题半透明、小标题也半透明的样子：两个标题都在，又都
  /// 看不清。只在大标题那一段里吸，往下读正文时停在哪都不动。
  void _settleTitle(ScrollEndNotification n) {
    if (!widget.large) return;
    final h = _largeH;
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

    final barBottom = inset.top + barHeight;

    // 顶栏、吸顶行与它们背后的模糊都不在列表里，而是叠在列表上面：模糊要盖住从屏
    // 幕顶端到吸顶区下缘的一整片，一层就够，分在两个吸顶块里各糊各的，接缝处必然
    // 断开。列表里只给它们留出同样高的空位。
    Widget scroll = widget.scroller ?? CustomScrollView(
      controller: widget.controller,
      keyboardDismissBehavior: widget.keyboardDismissBehavior,
      physics: widget.onRefresh == null
          ? null
          : const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: barBottom)),
        if (widget.large)
          SliverToBoxAdapter(
            child: MeasureHeight(
              onHeight: _onLargeHeight,
              child: _LargeTitle(
                title: widget.title,
                long: widget.longTitle,
                custom: widget.largeTitle,
                header: widget.header,
                opacity: _largeOpacity,
              ),
            ),
          ),
        if (hasPinned)
          SliverToBoxAdapter(
            child: ValueListenableBuilder(
              valueListenable: _pinnedHeight,
              builder: (context, h, _) => SizedBox(height: h),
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

    // 停在大标题半截时就近吸附，见 [_settleTitle]。
    scroll = NotificationListener<ScrollEndNotification>(
      onNotification: (n) {
        if (n.depth == 0 && n.metrics.axis == Axis.vertical) _settleTitle(n);
        return false;
      },
      child: scroll,
    );

    if (widget.onRefresh case final onRefresh?) {
      scroll = RefreshIndicator(
        onRefresh: onRefresh,
        edgeOffset: inset.top + barHeight,
        child: scroll,
      );
    }

    Widget page = Stack(
      children: [
        RepaintBoundary(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: _onMetrics,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: scroll,
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: _ChromeBlur(
              chrome: _chrome,
              shift: _bar,
              barBottom: barBottom,
              color: widget.color,
            ),
          ),
        ),
        if (hasPinned)
          _PinnedRow(
            drop: _pinnedDrop,
            shift: _bar,
            barBottom: barBottom,
            onHeight: _onPinnedHeight,
            child: widget.pinned!,
          ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: _TopBar(
            title: widget.mode?.title ?? widget.title,
            leading: widget.mode == null ? widget.titleLeading : null,
            actions: widget.mode?.actions ?? widget.actions,
            titleOpacity: widget.mode == null && widget.barChild == null ? _titleOpacity : kAlwaysCompleteAnimation,
            shift: _bar,
            onClose: widget.mode?.onClose,
            child: widget.mode == null ? widget.barChild : null,
          ),
        ),
      ],
    );
    final scaffold = Scaffold.maybeOf(context);
    if (scaffold != null && (widget.bottomBar != null || snackFloors[scaffold] == _floor)) {
      snackFloors[scaffold] = widget.bottomBar == null ? null : _floor;
    }
    // 底部那一块有了、没了时从下沿滑进来、滑出去。没有时也留着这一层：换掉父级，整页会被
    // 拆掉重建，滚到哪里都丢了。
    page = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: page),
        _BottomSlot(
          child: switch (widget.bottomBar) {
            final bar? => SafeArea(key: _floor, top: false, child: bar),
            null => null,
          },
        ),
      ],
    );
    return RucSystemBars(
      child: ColoredBox(
        color: widget.color ?? context.colors.background,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: maxContentWidth),
            child: page,
          ),
        ),
      ),
    );
  }
}

/// [RucPage.bottomBar] 的位置：给了就从下沿升上来，换成 null 就降下去，降完才拿掉。
///
/// 高度与位移一起变，看着是整块在滑，不是被压扁。页面一建出来就有的直接在。
class _BottomSlot extends StatefulWidget {
  const _BottomSlot({required this.child});

  final Widget? child;

  @override
  State<_BottomSlot> createState() => _BottomSlotState();
}

class _BottomSlotState extends State<_BottomSlot> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.child == null ? 0 : 1,
    duration: Motion.enter,
    reverseDuration: Motion.exit,
  )..addStatusListener((s) {
      if (s == AnimationStatus.dismissed && mounted) setState(() => _last = null);
    });
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.enterCurve,
    reverseCurve: Motion.backCurve,
  );
  late Widget? _last = widget.child;

  @override
  void initState() {
    super.initState();
    _curve;
    _last;
  }

  @override
  void didUpdateWidget(_BottomSlot old) {
    super.didUpdateWidget(old);
    if (widget.child != null) _last = widget.child;
    if ((old.child == null) == (widget.child == null)) return;
    final show = widget.child != null;
    if (Motion.reduced(context)) {
      _controller.value = show ? 1 : 0;
      if (!show) _last = null;
    } else {
      show ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _controller,
        builder: (context, child) => ClipRect(
          clipBehavior: _controller.isCompleted ? Clip.none : Clip.hardEdge,
          child: Align(alignment: Alignment.topCenter, heightFactor: _curve.value, child: child),
        ),
        child: IgnorePointer(ignoring: widget.child == null, child: _last ?? const SizedBox.shrink()),
      );
}

/// 不滚动的页面（付款码、扫码）的骨架：与 [RucPage] 收起后的样子一样，一行
/// 顶栏加正文。正文从顶栏下面开始，不钻到它底下。
class RucFixedPage extends StatelessWidget {
  const RucFixedPage({
    super.key,
    required this.title,
    this.actions = const [],
    this.pinned,
    this.barChild,
    required this.body,
  });

  final String title;
  final List<Widget> actions;
  final Widget? pinned;

  /// 顶栏里换掉标题的东西，如引导的进度。
  final Widget? barChild;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return RucSystemBars(
      child: ColoredBox(
        color: context.colors.background,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: maxContentWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _BarRow(
                  title: title,
                  titleOpacity: const AlwaysStoppedAnimation(1),
                  actions: actions,
                  child: barChild,
                ),
                ?pinned,
                // 不滚动的正文没有可以钻到手势条底下的内容，底边照旧让开。
                Expanded(child: SafeArea(top: false, child: body)),
              ],
            ),
          ),
        ),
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
class RucBarAction extends StatelessWidget implements RucBarItem {
  const RucBarAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.badge = false,
    this.count = 0,
    this.busy = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 右上角一个人大红小点，表示这里有生效中的设置（如筛选）。
  final bool badge;

  /// 右上角的件数，为 0 时没有。读屏念的写在 [tooltip] 里。
  final int count;

  /// 点下去之后、结果回来之前：图标换成转圈，按钮暂时不能点。转圈与图标同宽同高，
  /// 两种状态之间不跳。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    if (RucGlassGroup.contains(context)) return _buildGrouped(context);
    final c = context.colors;
    final enabled = onPressed != null && !busy;
    final opaque = rucReduceTransparency(context);
    final button = GlassButton(
      useOwnLayer: true,
      settings: opaque ? floatingGlassSettings(context) : null,
      width: 44,
      height: 44,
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
            ? RucSpinner(
                key: const ValueKey('busy'),
                size: 18,
                color: c.textTertiary,
              )
            // 换了图标（按周、按天）也在原地交替，不硬切。
            : Icon(icon,
                key: ValueKey(icon),
                size: 22,
                color: c.textPrimary),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tooltip,
        child: _Counted(
          count: count,
          child: _Dotted(
          shown: badge,
          inset: 6,
          // 可点时不套 Opacity（避免打断顶栏按钮的 GlassBackdropGroup 共用读取）。
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: onPressed == null ? 0.4 : 1.0),
            duration: Motion.press,
            curve: Motion.pressCurve,
            builder: (context, opacity, child) =>
                opacity >= 1 ? child! : Opacity(opacity: opacity, child: child),
            child: button,
          ),
        )),
      ),
    );
  }

  /// 同组多个顶栏图标合进一枚共享玻璃胶囊时的槽位：不再各自包 [GlassButton]，
  /// 避免 Apple HIG 禁止的「玻璃叠玻璃」。
  Widget _buildGrouped(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null && !busy;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        excludeSemantics: true,
        child: RucPressScale(
          scale: 0.90,
          enabled: enabled,
          child: InkResponse(
            onTap: enabled ? onPressed : null,
            radius: 20,
            highlightShape: BoxShape.circle,
            child: _Counted(
              count: count,
              child: SizedBox.square(
              dimension: 44,
              child: Center(
                child: _Dotted(
                  shown: badge,
                  inset: -2,
                  child: AnimatedOpacity(
                    opacity: onPressed == null ? 0.4 : 1.0,
                    duration: Motion.press,
                    curve: Motion.pressCurve,
                    child: RucSwitcher(
                      fast: true,
                      scale: true,
                      alignment: Alignment.center,
                      child: busy
                          ? RucSpinner(
                              key: const ValueKey('busy'),
                              size: 18,
                              color: c.textTertiary,
                            )
                          : Icon(icon,
                              key: ValueKey(icon),
                              size: 22,
                              color: c.textPrimary),
                    ),
                  ),
                ),
              ),
            )),
          ),
        ),
      ),
    );
  }
}

/// 右上角的小红点：筛选生效时长出来，清掉时缩回去。
class _Dotted extends StatelessWidget {
  const _Dotted({required this.shown, required this.inset, required this.child});

  final bool shown;

  /// 离右上角两边多远，负数是挂在外面。
  final double inset;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
        clipBehavior: Clip.none,
        children: [
          child,
          PositionedDirectional(
            top: inset,
            end: inset,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: shown ? 1 : 0,
                duration: Motion.press,
                curve: Motion.pressCurve,
                child: AnimatedScale(
                  scale: shown || Motion.reduced(context) ? 1 : 0.4,
                  duration: Motion.press,
                  curve: Motion.pressCurve,
                  child: SizedBox.square(
                    dimension: 7,
                    child: DecoratedBox(
                        decoration: BoxDecoration(color: context.colors.brand, shape: BoxShape.circle)),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
}

/// 顶栏图标右上角的件数，有了、没了时淡入淡出。
class _Counted extends StatelessWidget {
  const _Counted({required this.count, required this.child});

  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Stack(
      children: [
        child,
        PositionedDirectional(
          top: 4,
          end: 5,
          child: IgnorePointer(
            child: RucSwitcher(
              fast: true,
              scale: true,
              alignment: Alignment.center,
              child: count == 0
                  ? const SizedBox.shrink(key: ValueKey(0))
                  : Container(
                      key: ValueKey(count),
                      constraints: const BoxConstraints(minWidth: 16),
                      height: 16,
                      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(color: c.textPrimary, shape: const StadiumBorder()),
                      child: Text(
                        count > 99 ? '99+' : '$count',
                        textScaler: TextScaler.noScaling,
                        style: context.type.rowMeta.copyWith(
                          fontSize: 10.5,
                          height: 1,
                          color: c.background,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 顶栏右侧写着字的动作，如日程页的「今天」。用不上时收成零宽，同组的玻璃跟着变窄。
class RucBarTextAction extends StatelessWidget implements RucBarItem {
  const RucBarTextAction({super.key, required this.label, required this.shown, required this.onPressed});

  final String label;
  final ValueListenable<bool> shown;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: shown,
      builder: (context, shown, child) => ExcludeSemantics(
        excluding: !shown,
        child: IgnorePointer(
          ignoring: !shown,
          child: ClipRect(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: shown ? 1 : 0),
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              builder: (context, t, child) => Align(
                alignment: Alignment.centerRight,
                widthFactor: t,
                child: Opacity(opacity: t, child: child),
              ),
              child: child,
            ),
          ),
        ),
      ),
      child: Semantics(
        button: true,
        child: RucPressScale(
          child: InkResponse(
            onTap: onPressed,
            radius: 24,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 54, minHeight: 44),
              child: Center(
                widthFactor: 1,
                child: Padding(
                  padding: const EdgeInsets.only(left: Gap.m, right: Gap.s),
                  child: Text(label, maxLines: 1, style: context.type.button.copyWith(fontSize: 14)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶栏右侧多个相邻的按钮（[RucBarItem]）合并为一枚共享液态玻璃胶囊（对齐 Apple HIG 工具栏分组）。
class _GroupedBarActions extends StatelessWidget {
  const _GroupedBarActions(this.actions);

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final opaque = rucReduceTransparency(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: GlassContainer(
        useOwnLayer: true,
        settings: opaque ? floatingGlassSettings(context) : null,
        height: 44,
        shape: const LiquidRoundedSuperellipse(borderRadius: 22),
        child: RucGlassGroup(
          child: Material(
            type: MaterialType.transparency,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              // 多了、少了一个按钮，玻璃的宽跟着滑过去。
              child: RucResize(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: actions,
                ),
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
    required this.leading,
    required this.actions,
    required this.titleOpacity,
    required this.shift,
    this.onClose,
    this.child,
  });

  final String title;
  final VoidCallback? onClose;
  final Widget? child;
  final Widget? leading;
  final List<Widget> actions;
  final ValueListenable<double> titleOpacity;
  final ValueListenable<double> shift;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: SizedBox(
        height: barHeight,
        child: ValueListenableBuilder<double>(
          valueListenable: shift,
          builder: (context, shift, child) {
            final hidden = (shift / barHeight).clamp(0.0, 1.0);
            return ClipRect(
              clipper: _BarClipper(shift),
              clipBehavior: shift > 0 ? Clip.hardEdge : Clip.none,
              child: Transform.translate(
                offset: Offset(0, -shift),
                child: Opacity(opacity: 1 - hidden, child: child),
              ),
            );
          },
          child: _BarRow(
            titleOpacity: titleOpacity,
            title: title,
            leading: leading,
            actions: actions,
            statusInset: false,
            onClose: onClose,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 顶栏让开时往上滑进状态栏底下，裁在状态栏下缘：不压到时间与电量上。
///
/// 只裁上边。玻璃的阴影和按住时撑大的那一圈都超出这一行，左右和下边要留给它们；停着
/// 不动时上边也不裁。刚开始滑的一小段里，裁切的边从阴影之外移到状态栏下缘，阴影不会
/// 一下子少掉一截。
class _BarClipper extends CustomClipper<Rect> {
  const _BarClipper(this.shift);

  final double shift;

  /// 玻璃的阴影往上最多到这么远。
  static const _shade = 16.0;

  /// 比按住拖动时撑大的那一圈远得多，等于不裁。
  static const _open = 400.0;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-_open, math.min(0, shift - _shade), size.width + _open, size.height + _open);

  @override
  bool shouldReclip(_BarClipper oldClipper) => oldClipper.shift != shift;
}

/// 顶栏的那一行：状态栏的高度，加上 [barHeight] 高的返回键、小标题与动作。
class _BarRow extends StatelessWidget {
  const _BarRow({
    required this.title,
    this.leading,
    required this.titleOpacity,
    required this.actions,
    this.statusInset = true,
    this.onClose,
    this.child,
  });

  /// 给了就是关闭临时的模式，不是退出这一页。
  final VoidCallback? onClose;

  /// 换掉标题的东西。
  final Widget? child;

  final String title;
  final Widget? leading;
  final ValueListenable<double> titleOpacity;
  final List<Widget> actions;

  /// 上面是否让出状态栏的高度。
  final bool statusInset;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final canPop = route?.impliesAppBarDismissal ?? false;
    // 与 Material 的 AppBar 一致：从下往上推入的全屏对话框用「关闭」，其余用「返回」。
    final closes = route is PageRoute && route.fullscreenDialog;
    final material = MaterialLocalizations.of(context);
    final grouped = actions.length > 1 && actions.every((a) => a is RucBarItem);
    return Padding(
      padding: EdgeInsets.only(
          top: statusInset ? MediaQuery.paddingOf(context).top : 0),
      child: SizedBox(
        height: barHeight,
        child: Row(
          children: [
            if (canPop || onClose != null)
              Padding(
                padding: const EdgeInsets.only(left: floatInset - 2, right: Gap.xs),
                child: RucBarAction(
                  icon: closes || onClose != null ? Icons.close_rounded : Icons.arrow_back_rounded,
                  tooltip: closes || onClose != null
                      ? material.closeButtonTooltip
                      : material.backButtonTooltip,
                  onPressed: onClose ?? () => Navigator.maybePop(context),
                ),
              )
            else
              const SizedBox(width: pageInset + Gap.xs),
            // 换了标题、换成临时的顶栏时新旧交替；跟着滚动显隐的那一下不归它管。
            Expanded(
              child: RucSwitcher(
                alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                child: ValueListenableBuilder<double>(
                key: ValueKey((onClose != null, child != null)),
                valueListenable: titleOpacity,
                builder: (context, opacity, child) {
                  // 完全淡出时不放进树里：大标题还在的时候，读屏不该把标题念两遍。
                  if (opacity <= 0) return const SizedBox.shrink();
                  return opacity >= 1
                      ? child!
                      : Opacity(opacity: opacity, child: child);
                },
                child: child ?? Row(
                  children: [
                    if (leading != null) ...[leading!, const SizedBox(width: Gap.s)],
                    // 只换了标题时只换字，旁边的 [leading] 不动。
                    Flexible(
                      child: RucSwitcher(
                        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                        child: Text(
                          title,
                          key: ValueKey(title),
                          style: context.type.barTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              )),
            ),
            // 多选时动作整组换掉、从一个变成一组：交替淡入淡出。同一组里增减由玻璃自己变宽变窄。
            RucSwitcher(
              glass: true,
              alignment: AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
              child: KeyedSubtree(
                key: ValueKey((onClose != null, grouped, grouped ? 0 : actions.length)),
                child: grouped
                    ? _GroupedBarActions(actions)
                    : Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            ),
            const SizedBox(width: floatInset - 2),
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
    required this.opacity,
  });

  final String title;
  final bool long;
  final Widget? custom;
  final Widget? header;
  final ValueListenable<double> opacity;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: opacity,
      builder: (context, opacity, child) =>
          opacity >= 1 ? child! : Opacity(opacity: opacity, child: child),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            pageInset + Gap.xs, Gap.xs, pageInset, Gap.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            custom ??
                RucSwitcher(
                  resize: true,
                  alignment: AlignmentDirectional.topStart.resolve(Directionality.of(context)),
                  child: Text(title,
                      key: ValueKey(title),
                      style:
                          long ? context.type.heading : context.type.pageTitle),
                ),
            ?header,
          ],
        ),
      ),
    );
  }
}

/// 吸顶行：跟着大标题往上走，碰到顶栏下缘就停住；顶栏让开时一起往上。
class _PinnedRow extends StatelessWidget {
  const _PinnedRow({
    required this.drop,
    required this.shift,
    required this.barBottom,
    required this.onHeight,
    required this.child,
  });

  final ValueListenable<double> drop;
  final ValueListenable<double> shift;
  final double barBottom;
  final ValueChanged<double> onHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([drop, shift]),
      builder: (context, child) => Positioned(
        // 顶栏让开时跟着往上，最后贴住状态栏下缘。
        top: barBottom - shift.value + drop.value,
        left: 0,
        right: 0,
        child: child!,
      ),
      child: MeasureHeight(onHeight: onHeight, child: child),
    );
  }
}

/// 顶部吸顶区背后的底：页面底色由浓到淡，叠一层越往下越清的渐进模糊。
///
/// 只在内容真的钻到顶栏底下时出现，还没滚动时顶栏是透明的，与页面连成一片。盖住
/// 的范围从屏幕顶端（状态栏也在内）到吸顶区的下缘，再往下拖一段渐隐的尾巴：内容
/// 不是被一条直线切开，而是慢慢没进去。
///
/// 渐进模糊用 liquid_glass_widgets 的 [ProgressiveBlur]：一次取背景、在着色器里按
/// 位置改变模糊半径。几层裁切高度不同的 [BackdropFilter] 叠出来的做法每层边上都
/// 有一道硬边；在模糊外面套 [ShaderMask] 的做法在 Impeller 上根本不生效。
class _ChromeBlur extends StatelessWidget {
  const _ChromeBlur({
    required this.chrome,
    required this.shift,
    required this.barBottom,
    this.color,
  });

  final ValueListenable<({double t, bool stuck, double pinnedH})> chrome;
  final ValueListenable<double> shift;
  final double barBottom;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final bg = color ?? context.colors.background;
    return ListenableBuilder(
      listenable: Listenable.merge([chrome, shift]),
      builder: (context, _) {
        final (:t, :stuck, :pinnedH) = chrome.value;
        // 渐显：滚进去的头一小段里由无到有，不是一下子冒出来。
        if (t <= 0) return const SizedBox.shrink();
        // 顶栏让开时模糊跟着收上去，但状态栏那一段始终盖着。
        final solid = barBottom - shift.value + (stuck ? pinnedH : 0);
        final height = solid + _fadeTail;
        final opaque = rucReduceTransparency(context);
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (!opaque)
                  ValueListenableBuilder(
                    valueListenable: DebugRender.blur,
                    builder: (context, on, _) => on
                        ? ProgressiveBlur(maxSigma: 14 * t, falloff: 2.2)
                        : const SizedBox.expand(),
                  ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        bg.withValues(alpha: (opaque ? 0.96 : 0.78) * t),
                        bg.withValues(alpha: (opaque ? 0.88 : 0.62) * t),
                        bg.withValues(alpha: 0),
                      ],
                      stops: [0, solid / height, 1],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 跟着滚动距离让开、回来的一段位移，0 是完全露出，[extent] 是完全让开。
///
/// 往下滚多少就让开多少，往回滚立刻跟着回来，像标准顶栏的 floating 那样按距离走，
/// 不是到了某个点就放一段定时动画。松手时停在半截的，顺着最后的方向补完（snap）。
/// 顶栏与底栏用同一个，两者的手感一致。
class ScrollFollower extends ValueNotifier<double> {
  ScrollFollower({required TickerProvider vsync, required this.extent})
      : _snap = AnimationController.unbounded(vsync: vsync),
        super(0) {
    _snap.addListener(() => value = _snap.value);
  }

  /// 完全让开时的位移。底栏的这段距离跟着手势条的高度变，所以可以改。
  double extent;
  final AnimationController _snap;

  /// 减少动态效果时补完那一段直接到位。
  bool reduced = false;

  /// 滚了 [delta]（往下为正）。[room] 是此刻最多能让开多少：离顶端还近、内容不够
  /// 长时为 0，让开的部分也随之退回来。
  void follow(double delta, {double room = double.infinity}) {
    _snap.stop();
    if (delta != 0) _towardHidden = delta > 0;
    value = (value + delta).clamp(0.0, room.clamp(0.0, extent));
  }

  /// 最近一次滚动是不是往下。
  bool _towardHidden = false;

  /// 松手、惯性也停了：停在半截的，顺着最后那一下的方向补完——往回拖了一点就整个
  /// 出来，往下拖了一点就整个让开。
  void settle({double room = double.infinity}) {
    if (value == 0 || value == extent) return;
    _animate(_towardHidden && room >= extent ? extent : 0);
  }

  /// 不论滚到哪里，回到完全露出。
  void show() => _animate(0);

  void _animate(double target) {
    if (value == target) return;
    if (reduced) {
      _snap.stop();
      value = target;
      return;
    }
    _snap
      ..value = value
      ..animateTo(target,
          duration: Motion.enter,
          curve: Motion.enterCurve);
  }

  @override
  void dispose() {
    _snap.dispose();
    super.dispose();
  }
}

/// 把子组件布局后的高度报上去。
class MeasureHeight extends SingleChildRenderObjectWidget {
  const MeasureHeight({super.key, required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderMeasureHeight).onHeight = onHeight;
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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (attached) onHeight(h);
      });
    }
  }
}
