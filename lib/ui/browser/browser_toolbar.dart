import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/floating.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'tabs.dart';

/// 工具栏一格的高度，也是地址胶囊的高度。
const toolbarHeight = 48.0;

/// 浏览器底部的玻璃工具栏：后退（在起点时是关闭）、地址胶囊、标签页、更多。
///
/// 地址胶囊上的手势：左右滑切到相邻的标签页，往下拖收起到浮窗。
class BrowserToolbar extends StatelessWidget {
  const BrowserToolbar({
    super.key,
    required this.tab,
    required this.tabCount,
    required this.onBack,
    required this.onTabs,
    required this.onSwipeStart,
    required this.onSwipeUpdate,
    required this.onSwipeEnd,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.menu,
  });

  final BrowserTab tab;
  final int tabCount;
  final VoidCallback onBack;
  final VoidCallback onTabs;
  final VoidCallback onSwipeStart;
  final ValueChanged<double> onSwipeUpdate;
  final ValueChanged<double> onSwipeEnd;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragUpdate;
  final ValueChanged<double> onDragEnd;

  /// 「⋯」菜单，按用途分组。不能用的项（没有可前进的页）照样列出。
  final List<List<RucMenuItem>> menu;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final media = MediaQuery.of(context);
    final back = tab.canGoBack;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        floatInset,
        Gap.s,
        floatInset,
        media.padding.bottom + floatGap,
      ),
      child: SizedBox(
        height: toolbarHeight,
        child: Row(
          children: [
            _GlassIcon(
              tooltip: back ? l10n.webBack : l10n.webCloseTab,
              onTap: onBack,
              child: RucSwitcher(
                fast: true,
                scale: true,
                alignment: Alignment.center,
                // 能后退时是返回；退到这个标签页的起点，原地换成关闭。
                child: Icon(
                  back ? Icons.arrow_back_rounded : Icons.close_rounded,
                  key: ValueKey(back),
                  size: 22,
                  color: c.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: Gap.s),
            Expanded(
              child: GestureDetector(
                onHorizontalDragStart: (_) => onSwipeStart(),
                onHorizontalDragUpdate: (d) => onSwipeUpdate(d.delta.dx),
                onHorizontalDragEnd: (d) =>
                    onSwipeEnd(d.velocity.pixelsPerSecond.dx),
                onVerticalDragStart: (_) => onDragStart(),
                onVerticalDragUpdate: (d) => onDragUpdate(d.delta.dy),
                onVerticalDragEnd: (d) =>
                    onDragEnd(d.velocity.pixelsPerSecond.dy),
                child: _Address(tab: tab),
              ),
            ),
            const SizedBox(width: Gap.s),
            _GlassIcon(
              tooltip: l10n.webTabs,
              onTap: onTabs,
              child: _TabCount(count: tabCount),
            ),
            const SizedBox(width: Gap.s),
            RucMenu(
              semanticLabel: l10n.webMore,
              alignment: GlassMenuAlignment.bottomRight,
              groups: menu,
              triggerBuilder: (context, toggle) => _GlassIcon(
                tooltip: l10n.webMore,
                onTap: toggle,
                child: Icon(
                  Icons.more_horiz_rounded,
                  size: 24,
                  color: c.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlassIcon extends StatelessWidget {
  const _GlassIcon({
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: GlassButton(
      useOwnLayer: true,
      quality: floatingGlassQuality,
      settings: floatingGlassSettings(context),
      width: toolbarHeight,
      height: toolbarHeight,
      label: tooltip,
      onTap: onTap,
      icon: child,
    ),
  );
}

class _TabCount extends StatelessWidget {
  const _TabCount({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // 外面包一层 Center：按钮给的是撑满的约束，不松开的话方框会被拉满整个按钮。
    return Center(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: rucShape(Radii.mark + 2)
              .copyWith(side: BorderSide(color: c.textPrimary, width: 1.8)),
        ),
        child: SizedBox(
          height: 22,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Center(
              widthFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 14),
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.center,
                  child: Text(
                    '$count',
                    key: ValueKey(count),
                    textAlign: TextAlign.center,
                    style: context.type.figureS.copyWith(
                      fontSize: 12,
                      color: c.textPrimary,
                    ),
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

/// 地址胶囊：网站的域名居中，右边刷新（加载中是停止）。
///
/// 加载进度不另画一条线，而是一层淡人大红从胶囊左边铺到右边，形状就是胶囊本身；
/// 读满以后整层淡出。
class _Address extends StatelessWidget {
  const _Address({required this.tab});
  final BrowserTab tab;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = L10n.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final loading = tab.loading;
    return GlassContainer(
      useOwnLayer: true,
      quality: floatingGlassQuality,
      settings: floatingGlassSettings(context),
      height: toolbarHeight,
      shape: const LiquidRoundedSuperellipse(borderRadius: toolbarHeight / 2),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedOpacity(
            opacity: loading ? 1 : 0,
            // 读完时先铺满，再淡掉：一起动的话还没到头就看不见了。
            duration: loading ? Motion.press : Motion.page,
            curve: loading
                ? Motion.pressCurve
                : const Interval(0.5, 1, curve: Motion.exitCurve),
            child: TweenAnimationBuilder<double>(
              // 每次新开始加载、换了标签页都换一个 key，进度从零重新走，不从上一次的满格往回缩。
              key: ValueKey((tab.id, tab.loads)),
              tween: Tween(begin: 0, end: tab.progress),
              duration: Motion.of(context, Motion.page),
              curve: Motion.enterCurve,
              builder: (context, value, _) => FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: value.clamp(0.0, 1.0),
                child: ColoredBox(
                  color: c.brand.withValues(alpha: dark ? 0.22 : 0.12),
                ),
              ),
            ),
          ),
          Row(
            children: [
              const SizedBox(width: 40),
              Expanded(
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.center,
                  child: Text(
                    _display(tab.url),
                    key: ValueKey(_display(tab.url)),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.rowTitle,
                  ),
                ),
              ),
              SizedBox(
                width: 40,
                child: IconButton(
                  tooltip: loading ? l10n.webStop : l10n.webReload,
                  onPressed: () => loading
                      ? tab.controller?.stopLoading()
                      : tab.controller?.reload(),
                  icon: RucSwitcher(
                    fast: true,
                    scale: true,
                    alignment: Alignment.center,
                    child: Icon(
                      loading ? Icons.close_rounded : Icons.refresh_rounded,
                      key: ValueKey(loading),
                      size: 20,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 地址只显示主机名，去掉 www.。完整地址在「复制链接」里。
  static String _display(Uri url) => url.host.isEmpty
      ? url.toString()
      : url.host.replaceFirst(RegExp(r'^www\.'), '');
}

/// 页内查找：顶替工具栏的位置，键盘弹起时贴在键盘上方。
class FindBar extends StatefulWidget {
  const FindBar({super.key, required this.tab, required this.onDone});

  final BrowserTab tab;
  final VoidCallback onDone;

  @override
  State<FindBar> createState() => _FindBarState();
}

class _FindBarState extends State<FindBar> {
  final _text = TextEditingController();

  @override
  void dispose() {
    widget.tab.find?.clearMatches();
    widget.tab.findResult.value = (0, 0);
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final find = widget.tab.find;
    final bottom = MediaQuery.viewInsetsOf(context).bottom > 0
        ? 0.0
        : MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(Gap.m, Gap.s, Gap.m, bottom + Gap.s),
      child: SizedBox(
        height: toolbarHeight,
        child: Row(
          children: [
            Expanded(
              child: GlassContainer(
                useOwnLayer: true,
                height: toolbarHeight,
                shape: const LiquidRoundedSuperellipse(
                  borderRadius: toolbarHeight / 2,
                ),
                child: Row(
                  children: [
                    const SizedBox(width: Gap.l),
                    Expanded(
                      child: TextField(
                        controller: _text,
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        style: context.type.rowTitle,
                        decoration: InputDecoration.collapsed(
                          hintText: l10n.webFind,
                          hintStyle: context.type.rowTitle.copyWith(
                            color: c.textTertiary,
                          ),
                        ),
                        onChanged: (text) => text.isEmpty
                            ? find?.clearMatches()
                            : find?.findAll(find: text),
                        onSubmitted: (_) => find?.findNext(forward: true),
                      ),
                    ),
                    // 输入框清空、结果变了都要重画：结果停在 0/0 不变时，光听结果
                    // 不会在第一次输入后把计数显示出来。
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        widget.tab.findResult,
                        _text,
                      ]),
                      builder: (context, _) {
                        final (current, total) = widget.tab.findResult.value;
                        return RucSwitcher(
                          fast: true,
                          alignment: Alignment.centerRight,
                          child: _text.text.isEmpty
                              ? const SizedBox.shrink()
                              : Text(
                                  l10n.webFindCount(
                                    total == 0 ? 0 : current + 1,
                                    total,
                                  ),
                                  style: context.type.rowMeta.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                        );
                      },
                    ),
                    IconButton(
                      tooltip: l10n.webFindPrevious,
                      onPressed: () => find?.findNext(forward: false),
                      icon: Icon(
                        Icons.keyboard_arrow_up_rounded,
                        color: c.textPrimary,
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.webFindNext,
                      onPressed: () => find?.findNext(forward: true),
                      icon: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: Gap.s),
            GlassButton(
              useOwnLayer: true,
              width: 72,
              height: toolbarHeight,
              shape: const LiquidRoundedSuperellipse(
                borderRadius: toolbarHeight / 2,
              ),
              label: l10n.webDone,
              onTap: widget.onDone,
              icon: Text(l10n.webDone, style: context.type.action),
            ),
          ],
        ),
      ),
    );
  }
}
