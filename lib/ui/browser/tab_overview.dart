import 'dart:async';

import 'dart:math' as math;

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
    this.open = true,
    this.onClosed,
    required this.onDone,
    required this.onPick,
    required this.onCloseLast,
  });

  final BrowserTabs browser;

  /// 换成假就淡出，淡完了叫一声 [onClosed]，由外面拿掉。
  final bool open;
  final VoidCallback? onClosed;
  final VoidCallback onDone;
  final ValueChanged<BrowserTab> onPick;

  /// 最后一个标签页也关掉了：浏览器随之关闭。
  final VoidCallback onCloseLast;

  @override
  State<TabOverview> createState() => _TabOverviewState();
}

class _TabOverviewState extends State<TabOverview>
    with SingleTickerProviderStateMixin {
  late final _enter = AnimationController(
    vsync: this,
    duration: Motion.enter,
    reverseDuration: Motion.exit,
  );
  late final _curve = CurvedAnimation(
    parent: _enter,
    curve: Motion.enterCurve,
    reverseCurve: Motion.backCurve,
  );

  /// 画着的卡片与各自的位置。关掉的留在原位淡完才拿走，后面的同时补上来。
  late final _slots = <BrowserTab, int>{};
  Set<BrowserTab> _tabs = const {};

  /// 一打开就在的那几张跟着整层一起进来，不各自再来一遍。
  late final _first = {...widget.browser.tabs};

  @override
  void initState() {
    super.initState();
    _first;
    _place();
    widget.browser.addListener(_changed);
    _enter.forward();
  }

  @override
  void didUpdateWidget(TabOverview old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    if (widget.open) {
      _enter.forward();
    } else {
      unawaited(
        _enter.reverse().then((_) {
          if (mounted && !widget.open) widget.onClosed?.call();
        }),
      );
    }
  }

  void _place() {
    final tabs = widget.browser.tabs;
    _tabs = {...tabs};
    for (final (i, tab) in tabs.indexed) {
      _slots[tab] = i;
    }
  }

  void _changed() => setState(_place);

  @override
  void dispose() {
    widget.browser.removeListener(_changed);
    _curve.dispose();
    _enter.dispose();
    super.dispose();
  }

  void _close(BrowserTab tab) {
    if (widget.browser.tabs.length == 1) return widget.onCloseLast();
    closeTabs(ScaffoldMessenger.of(context), L10n.of(context), widget.browser, [
      tab,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final media = MediaQuery.of(context);
    final tabs = widget.browser.tabs;
    final reduced = Motion.reduced(context);

    return IgnorePointer(
      ignoring: !widget.open,
      child: FadeWhileMoving(
        opacity: _curve,
        child: ColoredBox(
          color: c.background,
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    pageInset,
                    media.padding.top + Gap.l,
                    pageInset,
                    Gap.l,
                  ),
                  child: AnimatedBuilder(
                    animation: _curve,
                    builder: (context, grid) => Transform.scale(
                      scale: reduced ? 1 : 0.94 + 0.06 * _curve.value,
                      child: grid,
                    ),
                    child: LayoutBuilder(
                      builder: (context, box) => _grid(box.maxWidth),
                    ),
                  ),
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
                        child: RucNumberText(
                          l10n.webTabCount(tabs.length),
                          value: tabs.length,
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
        ),
      ),
    );
  }

  /// 手机上两列，宽屏按宽度多排几列。标签页一般就几张，一次全建好；关掉一张，后面的滑过去补上。
  Widget _grid(double width) {
    final duration = Motion.of(context, Motion.enter);
    final active = widget.browser.active;
    final columns = math.max(2, width ~/ 220);
    final w = (width - Gap.m * (columns - 1)) / columns;
    final h = w / 0.62;
    final rows = (_tabs.length / columns).ceil();
    return AnimatedContainer(
      // 转屏时整份按新的宽度重新摆，不滑。
      key: ValueKey(width),
      duration: duration,
      curve: Motion.enterCurve,
      height: rows * h + (rows - 1).clamp(0, rows) * Gap.l,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final MapEntry(key: tab, value: i) in _slots.entries)
            AnimatedPositioned(
              key: ValueKey(tab.id),
              duration: duration,
              curve: Motion.enterCurve,
              left: (i % columns) * (w + Gap.m),
              top: (i ~/ columns) * (h + Gap.l),
              width: w,
              height: h,
              child: _Slot(
                here: _tabs.contains(tab),
                entering: !_first.contains(tab),
                onGone: () => setState(() {
                  _slots.remove(tab);
                  // 撤销回来时是新来的，要再长出来一次。
                  _first.remove(tab);
                }),
                child: _Card(
                  tab: tab,
                  active: tab == active,
                  onTap: () => widget.onPick(tab),
                  onClose: () => _close(tab),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 一张卡片的进出：关掉时缩小一点、淡掉，撤销时从那里回来。
class _Slot extends StatefulWidget {
  const _Slot({
    required this.here,
    required this.entering,
    required this.onGone,
    required this.child,
  });

  final bool here;
  final bool entering;
  final VoidCallback onGone;
  final Widget child;

  @override
  State<_Slot> createState() => _SlotState();
}

class _SlotState extends State<_Slot> with SingleTickerProviderStateMixin {
  late final _shown = AnimationController(
    vsync: this,
    duration: Motion.enter,
    reverseDuration: Motion.exit,
    value: widget.entering ? 0 : 1,
  );
  late final _curve = CurvedAnimation(
    parent: _shown,
    curve: Motion.enterCurve,
    reverseCurve: Motion.backCurve,
  );

  @override
  void initState() {
    super.initState();
    if (widget.entering) _shown.forward();
  }

  @override
  void didUpdateWidget(_Slot old) {
    super.didUpdateWidget(old);
    if (old.here == widget.here) return;
    if (widget.here) {
      _shown.forward();
    } else {
      unawaited(
        _shown.reverse().then((_) {
          if (mounted && !widget.here) widget.onGone();
        }),
      );
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _shown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !widget.here,
    child: ScaleTransition(
      scale: Motion.reduced(context)
          ? const AlwaysStoppedAnimation(1)
          : _curve.drive(Tween(begin: 0.9, end: 1)),
      child: FadeWhileMoving(opacity: _curve, child: widget.child),
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({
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
              child: AnimatedContainer(
                duration: Motion.press,
                curve: Motion.pressCurve,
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
