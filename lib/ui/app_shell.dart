import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../l10n/l10n.dart';
import 'card/card_page.dart';
import 'services/services_page.dart';
import 'timetable/timetable_page.dart';
import 'today/tiles/tile_specs.dart';
import 'today/today_page.dart';

/// 四个标签页：今天 / 课表 / 校园卡 / 服务。
///
/// 前三个各回答一个问题：今天要做什么、这学期每周什么样、我的卡和钱怎么样。服务是
/// 兜底，按惯例放最后。今天与服务的分界线是**有无时间属性**，不是部门归属：「我
/// 预约了明天 15:00 的研讨室」属于今天，「我要订研讨室」属于服务。
///
/// 校园卡单占一个标签，是因为它是一整块能原生做的内容（余额、流水、账单、用水、
/// 电费），而且用得最勤。付款码本身不是标签页，是从这里弹出、用完就关的一页。
///
/// 标签页只给本应用自己原生渲染的界面。预约、办事这类学校已经做过移动端适配的
/// 系统不单独占一个标签页——那等于给 WebView 套了个标签页的壳，正是原门户「快捷
/// 导航」的错误。
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

/// 悬浮底栏本身的高度。
const _barHeight = 62.0;

/// 底栏离手势条（或屏幕底边）的距离。
const _barGap = Gap.s;

class _AppShellState extends State<AppShell> {
  int _index = 0;

  /// 每个标签页一个，由外壳持有：再点一次当前标签时用它滚回顶部。
  final _controllers = List.generate(4, (_) => ScrollController());

  /// 底栏此刻是否让开了。只由当前标签页的滚动决定。
  bool _barHidden = false;

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _select(int index) {
    if (index == _index) {
      // 再点一次当前标签：回到顶部，大标题展开。
      final controller = _controllers[index];
      if (controller.hasClients) {
        controller.animateTo(0,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic);
      }
      return;
    }
    setState(() {
      _index = index;
      // 换到别的标签，底栏一定在：刚点完它就消失，等于没给反馈。
      _barHidden = false;
    });
  }

  /// 往下读时底栏让开，往回滚时出来。
  ///
  /// 只认最外一层的纵向滚动：课表的横向翻周、页面里横着滚的胶囊条都不算。按每一
  /// 次滚动的方向判断，手指抬起后惯性滑动也算。滚不了多少的页面（不到两屏的余量）、
  /// 回到顶部、到了底部时都显示——内容就这么点，把底栏藏起来只会让人找不到它。
  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    if (n is! ScrollUpdateNotification) return false;
    final m = n.metrics;
    final delta = n.scrollDelta ?? 0;
    final hidden = switch (delta) {
      _ when m.maxScrollExtent < 240 || m.pixels < 40 || m.extentAfter < 2 =>
        false,
      > 2 => true,
      < -2 => false,
      _ => _barHidden,
    };
    if (hidden != _barHidden) setState(() => _barHidden = hidden);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    // 键盘弹起时底栏让开，免得夹在键盘与搜索结果之间；开着读屏导航时一直显示，
    // 藏起来的东西读屏找不到。
    final hidden = !media.accessibleNavigation &&
        (_barHidden || media.viewInsets.bottom > 0);
    // 各页面列表底部的留白：手势条、底栏与两者之间的距离，由外壳一次给足，页面不
    // 自己算。
    final reserved = media.padding.bottom + _barGap + _barHeight + Gap.s;

    return Scaffold(
      // 底栏放在 bottomNavigationBar 的位置、内容延伸到它后面：提示条（复制错误、
      // 固定到「今天」）这样才浮在底栏上方，而不是压在它上面。
      extendBody: true,
      body: MediaQuery(
        data: media.copyWith(
            padding: media.padding.copyWith(bottom: reserved)),
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          // 用 IndexedStack 而非按下标重建：切回来时滚动位置与已取到的数据都
          // 还在，否则每次切页都要重新请求一遍各系统。
          child: IndexedStack(
            index: _index,
            children: [
              TodayPage(
                controller: _controllers[0],
                nav: TodayNav(
                  openTimetable: () => _select(1),
                  openCard: () => _select(2),
                ),
              ),
              TimetablePage(controller: _controllers[1]),
              CardPage(active: _index == 2, controller: _controllers[2]),
              ServicesPage(controller: _controllers[3]),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _FloatingBar(
        hidden: hidden,
        bottom: media.padding.bottom + _barGap,
        child: _TabBar(
          index: _index,
          onSelect: _select,
          tabs: [
            (Icons.today_outlined, Icons.today, l10n.tabToday),
            (
              Icons.calendar_view_week_outlined,
              Icons.calendar_view_week,
              l10n.tabTimetable
            ),
            (Icons.credit_card_outlined, Icons.credit_card, l10n.tabCard),
            (Icons.apps_outlined, Icons.apps, l10n.tabServices),
          ],
        ),
      ),
    );
  }
}

/// 底栏外面那一圈：底边一段由淡到浓的页面底色与模糊，内容滚到底栏后面时不是被一
/// 条直线切开；以及底栏随滚动滑出、滑回。
class _FloatingBar extends StatelessWidget {
  const _FloatingBar({
    required this.hidden,
    required this.bottom,
    required this.child,
  });

  final bool hidden;

  /// 底栏下缘离屏幕底边多远。
  final double bottom;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bg = context.colors.background;
    final fade = bottom + _barHeight + Gap.xxl;
    return SizedBox(
      height: fade,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 渐隐的底只在底栏露着时才有：底栏让开以后，内容一直读到屏幕底边。
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: hidden ? 0 : 1,
                duration: const Duration(milliseconds: 200),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    for (final (sigma, from) in const [(3.0, 0.0), (10.0, 0.45)])
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        top: fade * from,
                        child: ClipRect(
                          child: BackdropFilter(
                            filter:
                                ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [bg.withValues(alpha: 0), bg.withValues(alpha: 0.6)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: pageInset,
            right: pageInset,
            bottom: bottom,
            height: _barHeight,
            child: AnimatedSlide(
              // 连同与底边的距离一起滑出屏幕。
              offset: hidden ? Offset(0, 1 + bottom / _barHeight + 0.2) : Offset.zero,
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

/// 胶囊形的标签栏。
///
/// 选中靠实心图标与加粗的字表示，不用人大红：红色留给钱。
class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.index,
    required this.onSelect,
    required this.tabs,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final List<(IconData, IconData, String)> tabs;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    const shape = StadiumBorder();
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipPath(
        clipper: const ShapeBorderClipper(shape: shape),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Material(
            color: c.surface.withValues(alpha: 0.78),
            shape: StadiumBorder(side: BorderSide(color: c.border, width: 0.5)),
            child: Row(
              children: [
                for (final (i, (icon, selectedIcon, label)) in tabs.indexed)
                  Expanded(
                    child: Semantics(
                      selected: i == index,
                      button: true,
                      child: InkWell(
                        onTap: () => onSelect(i),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              i == index ? selectedIcon : icon,
                              size: 23,
                              color: i == index ? c.textPrimary : c.textTertiary,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              label,
                              style: t.badge.copyWith(
                                fontSize: 11.5,
                                fontWeight:
                                    i == index ? FontWeight.w600 : FontWeight.w500,
                                color:
                                    i == index ? c.textPrimary : c.textTertiary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
