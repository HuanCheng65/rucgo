import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../debug/render_switches.dart';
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
    this.bottomBar,
  }) : assert((children == null) != (slivers == null),
            'children 与 slivers 只能给一个');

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

  /// 固定在底部、不跟着滚的一块，如提交按钮。手势条的留白归它，列表里不再留。
  final Widget? bottomBar;

  @override
  State<RucPage> createState() => _RucPageState();
}

class _RucPageState extends State<RucPage> with SingleTickerProviderStateMixin {
  /// 内容往上滚了多少。只记纵向、最外一层的滚动：课表的横向翻周、页面里嵌套的
  /// 横向列表都不算。
  final _offset = ValueNotifier<double>(0);

  /// 大标题那一块实际有多高。小标题在滚过它一半时出现，用实测的高度而不是估计
  /// 值：大标题可能折行，下面还可能挂着 [RucPage.header]。
  final _largeHeight = ValueNotifier<double>(0);

  /// [RucPage.pinned] 那一行实际有多高，列表里要给它留出同样高的一段。
  final _pinnedHeight = ValueNotifier<double>(0);

  /// 顶栏此刻往上让开了多少，0 到 [barHeight]。
  late final _bar = ScrollFollower(vsync: this, extent: barHeight);

  @override
  void dispose() {
    _offset.dispose();
    _largeHeight.dispose();
    _pinnedHeight.dispose();
    _bar.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final y = n.metrics.pixels;
    _offset.value = y;
    // 大标题还看得见时顶栏不让开：返回键与右侧的动作都在这一行上。大标题滚完以后
    // 才开始跟着内容走，回到大标题那一段时顶栏也跟着完全回来。
    final room = widget.large ? y - _largeHeight.value : y;
    switch (n) {
      case ScrollUpdateNotification(:final scrollDelta?):
        _bar.follow(scrollDelta, room: room);
      case ScrollEndNotification():
        _bar.settle(room: room);
      default:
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

    final barBottom = inset.top + barHeight;

    // 顶栏、吸顶行与它们背后的模糊都不在列表里，而是叠在列表上面：模糊要盖住从屏
    // 幕顶端到吸顶区下缘的一整片，一层就够，分在两个吸顶块里各糊各的，接缝处必然
    // 断开。列表里只给它们留出同样高的空位。
    Widget scroll = CustomScrollView(
      controller: widget.controller,
      keyboardDismissBehavior: widget.keyboardDismissBehavior,
      physics: widget.onRefresh == null
          ? null
          : const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: barBottom)),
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

    final large = widget.large ? _largeHeight : null;
    Widget page = Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: scroll,
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: _ChromeBlur(
              offset: _offset,
              shift: _bar,
              largeHeight: large,
              pinnedHeight: hasPinned ? _pinnedHeight : null,
              barBottom: barBottom,
            ),
          ),
        ),
        if (hasPinned)
          _PinnedRow(
            offset: _offset,
            shift: _bar,
            largeHeight: large,
            barBottom: barBottom,
            onHeight: (h) => _pinnedHeight.value = h,
            child: widget.pinned!,
          ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: _TopBar(
            title: widget.title,
            leading: widget.titleLeading,
            actions: widget.actions,
            offset: _offset,
            shift: _bar,
            // 没有大标题时，小标题从一开始就在。
            largeHeight: large,
          ),
        ),
      ],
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

/// 不滚动的页面（付款码、扫码）的骨架：与 [RucPage] 收起后的样子一样，一行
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
          _BarRow(title: title, titleOpacity: 1, actions: actions),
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
    required this.leading,
    required this.actions,
    required this.offset,
    required this.shift,
    required this.largeHeight,
  });

  final String title;
  final Widget? leading;
  final List<Widget> actions;
  final ValueNotifier<double> offset;
  final ValueListenable<double> shift;

  /// 为空表示没有大标题。
  final ValueNotifier<double>? largeHeight;

  @override
  Widget build(BuildContext context) {
    final large = largeHeight;
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      // 让开时往上滑进状态栏底下，裁在状态栏下缘：不压到时间与电量上。
      child: ClipRect(
        child: SizedBox(
          height: barHeight,
          child: ListenableBuilder(
            listenable: Listenable.merge([offset, shift, ?large]),
            builder: (context, _) {
              final hidden = shift.value / barHeight;
              return Transform.translate(
                offset: Offset(0, -shift.value),
                child: Opacity(
                  opacity: 1 - hidden,
                  child: _BarRow(
                    // 大标题差不多整个没进顶栏以后，小标题才淡入：两个标题不同时出现。
                    titleOpacity: large == null
                        ? 1.0
                        : ((offset.value - large.value * 0.7) /
                                (large.value * 0.25))
                            .clamp(0.0, 1.0),
                    title: title,
                    leading: leading,
                    actions: actions,
                    statusInset: false,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 顶栏的那一行：状态栏的高度，加上 [barHeight] 高的返回键、小标题与动作。
class _BarRow extends StatelessWidget {
  const _BarRow({
    required this.title,
    this.leading,
    required this.titleOpacity,
    required this.actions,
    this.statusInset = true,
  });

  final String title;
  final Widget? leading;
  final double titleOpacity;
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
    return Padding(
      padding: EdgeInsets.only(
          top: statusInset ? MediaQuery.paddingOf(context).top : 0),
      child: SizedBox(
        height: barHeight,
        child: Row(
          children: [
            if (canPop)
              Padding(
                padding: const EdgeInsets.only(left: Gap.s, right: Gap.xs),
                child: RucBarAction(
                  icon: closes ? Icons.close : Icons.arrow_back,
                  tooltip: closes
                      ? material.closeButtonTooltip
                      : material.backButtonTooltip,
                  onPressed: () => Navigator.maybePop(context),
                ),
              )
            else
              const SizedBox(width: pageInset + Gap.xs),
            Expanded(
              // 完全淡出时不放进树里：大标题还在的时候，读屏不该把标题念两遍。
              child: titleOpacity == 0
                  ? const SizedBox.shrink()
                  : Opacity(
                      opacity: titleOpacity,
                      child: Row(
                        children: [
                          if (leading != null) ...[leading!, const SizedBox(width: Gap.s)],
                          Flexible(
                            child: Text(
                              title,
                              style: context.type.barTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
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
        // 往上滚时随位移淡出；不做字号插值，中文在缩放过程中容易发糊。大标题一往上走
        // 就钻进顶栏的玻璃底下，到它钻进去一半左右时要已经淡没：淡得比走得慢，玻璃
        // 底下会透出半截字。
        final opacity =
            h == 0 ? 1.0 : (1 - offset.value / (h * 0.4)).clamp(0.0, 1.0);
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

/// 吸顶行：跟着大标题往上走，碰到顶栏下缘就停住；顶栏让开时一起往上。
class _PinnedRow extends StatelessWidget {
  const _PinnedRow({
    required this.offset,
    required this.shift,
    required this.largeHeight,
    required this.barBottom,
    required this.onHeight,
    required this.child,
  });

  final ValueNotifier<double> offset;
  final ValueListenable<double> shift;
  final ValueNotifier<double>? largeHeight;
  final double barBottom;
  final ValueChanged<double> onHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final large = largeHeight;
    return ListenableBuilder(
      listenable: Listenable.merge([offset, shift, ?large]),
      builder: (context, child) => Positioned(
        // 顶栏让开时跟着往上，最后贴住状态栏下缘。
        top: barBottom -
            shift.value +
            math.max(0, (large?.value ?? 0) - offset.value),
        left: 0,
        right: 0,
        child: child!,
      ),
      child: _MeasureHeight(onHeight: onHeight, child: child),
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
    required this.offset,
    required this.shift,
    required this.largeHeight,
    required this.pinnedHeight,
    required this.barBottom,
  });

  final ValueNotifier<double> offset;
  final ValueListenable<double> shift;
  final ValueNotifier<double>? largeHeight;
  final ValueNotifier<double>? pinnedHeight;
  final double barBottom;

  @override
  Widget build(BuildContext context) {
    final bg = context.colors.background;
    final large = largeHeight;
    final pinned = pinnedHeight;
    return ListenableBuilder(
      listenable: Listenable.merge([offset, shift, ?large, ?pinned]),
      builder: (context, _) {
        final y = offset.value;
        // 渐显：滚进去的头一小段里由无到有，不是一下子冒出来。
        final t = (y / Gap.m).clamp(0.0, 1.0);
        if (t == 0) return const SizedBox.shrink();
        // 吸顶行停住以后，内容也钻到它底下，模糊跟着盖到它的下缘。
        final stuck = pinned != null && y >= (large?.value ?? 0);
        // 顶栏让开时模糊跟着收上去，但状态栏那一段始终盖着。
        final solid = barBottom - shift.value + (stuck ? pinned.value : 0);
        final height = solid + _fadeTail;
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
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
                        bg.withValues(alpha: 0.78 * t),
                        bg.withValues(alpha: 0.62 * t),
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
    _snap
      ..value = value
      ..animateTo(target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic);
  }

  @override
  void dispose() {
    _snap.dispose();
    super.dispose();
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
