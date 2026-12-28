import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'browser.dart';
import 'browser_toolbar.dart';
import 'tabs.dart';

/// 标签页总览：两列卡片，每张是那一页最后的样子。点一张切过去，点角上的叉关掉。
class TabOverview extends StatefulWidget {
  const TabOverview({
    super.key,
    required this.browser,
    required this.onDone,
    required this.onPick,
    required this.onCloseLast,
  });

  final BrowserTabs browser;
  final VoidCallback onDone;
  final ValueChanged<BrowserTab> onPick;

  /// 最后一个标签页也关掉了：浏览器随之关闭。
  final VoidCallback onCloseLast;

  @override
  State<TabOverview> createState() => _TabOverviewState();
}

class _TabOverviewState extends State<TabOverview>
    with SingleTickerProviderStateMixin {
  late final _enter = AnimationController(vsync: this, duration: Motion.enter);

  @override
  void initState() {
    super.initState();
    widget.browser.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _enter.value = 1;
    } else if (_enter.value == 0) {
      _enter.forward();
    }
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    widget.browser.removeListener(_changed);
    _enter.dispose();
    super.dispose();
  }

  void _close(BrowserTab tab) {
    if (widget.browser.tabs.length == 1) return widget.onCloseLast();
    closeTabs(ScaffoldMessenger.of(context), L10n.of(context), widget.browser, [tab]);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final media = MediaQuery.of(context);
    final tabs = widget.browser.tabs;
    final active = widget.browser.active;
    final curved = CurvedAnimation(parent: _enter, curve: Motion.enterCurve);

    return ColoredBox(
      color: c.background,
      child: Column(
        children: [
          Expanded(
            child: GridView.builder(
              padding: EdgeInsets.fromLTRB(
                pageInset,
                media.padding.top + Gap.l,
                pageInset,
                Gap.l,
              ),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: Gap.l,
                crossAxisSpacing: Gap.m,
                childAspectRatio: 0.62,
              ),
              itemCount: tabs.length,
              itemBuilder: (context, i) {
                final tab = tabs[i];
                return FadeTransition(
                  opacity: curved,
                  child: ScaleTransition(
                    scale: Tween(begin: 0.94, end: 1.0).animate(curved),
                    child: _Card(
                      key: ValueKey(tab.id),
                      tab: tab,
                      active: tab == active,
                      onTap: () => widget.onPick(tab),
                      onClose: () => _close(tab),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              pageInset,
              Gap.s,
              Gap.m,
              media.padding.bottom + Gap.s,
            ),
            child: SizedBox(
              height: toolbarHeight,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.webTabCount(tabs.length),
                      style: context.type.rowMeta,
                    ),
                  ),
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
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.tab,
    required this.active,
    required this.onTap,
    required this.onClose,
  });

  final BrowserTab tab;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = L10n.of(context);
    return RucPressScale(
      scale: 0.97,
      child: GestureDetector(
        onTap: onTap,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              foregroundDecoration: ShapeDecoration(
                shape: rucShape(Radii.card).copyWith(
                  side: active
                      ? BorderSide(color: c.textPrimary, width: 2.5)
                      : BorderSide(color: c.border),
                ),
              ),
              decoration: ShapeDecoration(
                color: c.surface,
                shape: rucShape(Radii.card),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TabSnapshot(tab: tab),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: RucPressScale(
                      scale: 0.90,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onClose,
                        child: SizedBox.square(
                          dimension: 44,
                          child: Center(
                            child: IgnorePointer(
                              child: GlassButton(
                                useOwnLayer: true,
                                width: 30,
                                height: 30,
                                iconSize: 16,
                                label: l10n.webCloseTab,
                                onTap: onClose,
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: c.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: Gap.s),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
            child: Text(
              tab.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.rowMeta.copyWith(color: c.textPrimary),
            ),
          ),
        ],
      ),
    ),
    );
  }
}

/// 标签页最后的样子。还没拍过的（刚在后台开的）先显示标题与域名。
class TabSnapshot extends StatelessWidget {
  const TabSnapshot({super.key, required this.tab});
  final BrowserTab tab;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final shot = tab.snapshot;
    if (shot != null) {
      // 截图是整屏的原尺寸，按显示的宽度解码：总览里一张卡片只有半屏宽，原样解码
      // 要多占三四倍内存。左右滑时露出来的那页是整屏宽，照样按它自己的宽度来。
      return LayoutBuilder(
        builder: (context, constraints) => Image.memory(
          shot,
          cacheWidth:
              (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context))
                  .round(),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          gaplessPlayback: true,
        ),
      );
    }
    return ColoredBox(
      color: c.surface,
      child: Padding(
        padding: const EdgeInsets.all(Gap.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tab.title,
              style: context.type.rowTitle,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: Gap.xs),
            Text(tab.url.host, style: context.type.rowMeta),
          ],
        ),
      ),
    );
  }
}
