import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/session_manager.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'browser.dart';
import 'browser_actions.dart';
import 'browser_toolbar.dart';
import 'tab_overview.dart';
import 'tab_view.dart';
import 'tabs.dart';
import 'web_error_view.dart';

/// 内置浏览器：当前标签页的网页，底下一条玻璃工具栏。
///
/// 网页不钻到工具栏底下。学校的移动端页面（校园卡、办事大厅的移动版）常有固定在
/// 底边的按钮条，被工具栏盖住就点不到了；所以网页只铺到工具栏上沿，工具栏下面是
/// 页面底色。
class BrowserPage extends ConsumerStatefulWidget {
  const BrowserPage({super.key, required this.route});

  final BrowserRoute route;

  @override
  ConsumerState<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends ConsumerState<BrowserPage>
    with TickerProviderStateMixin {
  late final BrowserTabs _browser = widget.route.browser;

  bool _overview = false;
  bool _finding = false;

  /// 在工具栏上左右滑切标签页时，网页跟着手指走的距离。
  late final _swipe = AnimationController.unbounded(vsync: this);
  int _swipeStep = 0;

  /// 在工具栏上往下拖收起时，整页跟着往下走的距离。
  late final _drag = AnimationController.unbounded(vsync: this);

  // 整页只跟着标签页的增减、切换重画。当前标签页自己的变化（加载进度每走一点、
  // 标题、能否后退）只重画用到它的工具栏这一圈，不连带网页：进度一秒变好几次，
  // 每次都把整页连同 WebView 重建一遍，滚动和动画就会掉帧。
  @override
  void initState() {
    super.initState();
    _browser.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _browser.removeListener(_changed);
    _swipe.dispose();
    _drag.dispose();
    super.dispose();
  }

  BrowserTab get _tab => _browser.active!;

  // ---------------------------------------------------------------------------
  // 关闭、收起、返回

  /// 关掉当前标签页，回到应用。别的标签页留在浮窗里。
  void _close() {
    widget.route.closeOnExit(_tab);
    Navigator.of(context).pop();
  }

  Future<void> _collapse() async {
    await snapshot(_tab);
    if (!mounted) return;
    widget.route.collapse();
  }

  void _back() {
    if (_tab.canGoBack) {
      _tab.controller!.goBack();
    } else {
      _close();
    }
  }

  // ---------------------------------------------------------------------------
  // 左右滑切标签页

  void _swipeUpdate(double dx) {
    final step = dx < 0 ? 1 : -1;
    if (step != _swipeStep) {
      _swipeStep = step;
      // 开始滑的时候给当前页拍一张，切走以后它在总览与下一次滑动里露出来。
      unawaited(snapshot(_tab));
    }
    final room = _browser.neighbor(step) == null;
    // 那一边没有标签页：只给一点阻力，告诉用户到头了。
    _swipe.value += room ? dx * 0.25 : dx;
  }

  void _swipeEnd(double velocity) {
    final width = MediaQuery.sizeOf(context).width;
    final next = _browser.neighbor(_swipeStep);
    final far = _swipe.value.abs() > width * 0.25 || velocity.abs() > 700;
    final commit = next != null && far && velocity.sign != _swipeStep.sign;
    if (Motion.reduced(context)) {
      _swipe.value = 0;
      if (commit) _browser.activate(next);
      return;
    }
    final target = commit ? -_swipeStep * width : 0.0;
    final simulation = SpringSimulation(
      Motion.spring,
      _swipe.value,
      target,
      velocity,
    );
    _swipe.animateWith(simulation).whenComplete(() {
      if (!mounted) return;
      if (commit) {
        _browser.activate(next);
        _swipe.value = 0;
      }
      _swipeStep = 0;
    });
  }

  // ---------------------------------------------------------------------------
  // 往下拖收起

  void _dragUpdate(double dy) => _drag.value = (_drag.value + dy).clamp(0, 400);

  void _dragEnd(double velocity) {
    if (_drag.value > 80 || velocity > 900) {
      _drag.value = 0;
      unawaited(_collapse());
      return;
    }
    _drag.animateWith(
      SpringSimulation(Motion.spring, _drag.value, 0, velocity),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = _browser.active;
    // 最后一个标签页被网页自己关掉（window.close）以后，路由还在退场。
    if (active == null) return const SizedBox.shrink();
    final c = context.colors;
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    // 打字时让出工具栏，键盘上方全留给网页；查找条例外，它就是在打字。
    final keyboard = media.viewInsets.bottom > 0;
    final finding = _finding;
    // 网页这一块在监听当前标签页的那一圈外面建好，那一圈重画时原样复用，不重建。
    final pages = ClipRect(
      child: _Pages(
        browser: _browser,
        swipe: _swipe,
        step: _swipeStep,
        onRetry: () => retry(active),
      ),
    );

    return ListenableBuilder(
      listenable: active,
      builder: (context, _) => PopScope(
        // 返回键先在页面内后退，退到起点才关掉这个标签页。退到起点时交给系统，
        // 预测性返回就能预览关掉这一页。
        canPop: !_overview && !finding && !active.canGoBack,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            if (!widget.route.collapsing) widget.route.closeOnExit(active);
            return;
          }
          if (_overview) return setState(() => _overview = false);
          if (finding) return setState(() => _finding = false);
          active.controller?.goBack();
        },
        child: RucSystemBars(
          child: Scaffold(
            backgroundColor: c.background,
            body: AnimatedBuilder(
              animation: _drag,
              builder: (context, child) => Transform.translate(
                offset: Offset(0, _drag.value * 0.5),
                child: child,
              ),
              child: Stack(
                children: [
                  Column(
                    children: [
                      SizedBox(height: media.padding.top),
                      Expanded(child: pages),
                      // 落到统一认证的登录页：说一句登录完会回来，用户不必担心要重新找。
                      if (!keyboard && SessionManager.atLoginPage(active.url))
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            pageInset + Gap.xs,
                            Gap.m,
                            pageInset,
                            0,
                          ),
                          child: Text(
                            l10n.webCasBanner,
                            style: context.type.rowMeta,
                          ),
                        ),
                      if (finding)
                        FindBar(
                          tab: active,
                          onDone: () => setState(() => _finding = false),
                        )
                      else if (!keyboard)
                        BrowserToolbar(
                          tab: active,
                          tabCount: _browser.tabs.length,
                          onBack: _back,
                          onTabs: () async {
                            await snapshot(active);
                            if (mounted) setState(() => _overview = true);
                          },
                          onSwipeUpdate: _swipeUpdate,
                          onSwipeEnd: _swipeEnd,
                          onDragUpdate: _dragUpdate,
                          onDragEnd: _dragEnd,
                          menu: [
                            [
                              RucMenuItem(
                                icon: Icons.arrow_forward_rounded,
                                label: l10n.webForward,
                                onTap: active.canGoForward
                                    ? () => active.controller?.goForward()
                                    : null,
                              ),
                              RucMenuItem(
                                icon: Icons.ios_share_rounded,
                                label: l10n.webShare,
                                onTap: () => shareLink(active.url),
                              ),
                              RucMenuItem(
                                icon: Icons.link_rounded,
                                label: l10n.webCopyLink,
                                onTap: () => copyLink(context, active.url),
                              ),
                            ],
                            [
                              RucMenuItem(
                                icon: Icons.search_rounded,
                                label: l10n.webFind,
                                onTap: () => setState(() => _finding = true),
                              ),
                              RucMenuItem(
                                icon: Icons.download_rounded,
                                label: l10n.webDownloads,
                                onTap: () => showDownloads(context),
                              ),
                              RucMenuItem(
                                icon: Icons.open_in_browser_rounded,
                                label: l10n.webOpenInBrowser,
                                onTap: () => openInSystemBrowser(context, active.url),
                              ),
                            ],
                            [
                              RucMenuItem(
                                icon: Icons.keyboard_arrow_down_rounded,
                                label: l10n.webCollapse,
                                onTap: _collapse,
                              ),
                              RucMenuItem(
                                icon: Icons.close_rounded,
                                label: l10n.webCloseTab,
                                onTap: _close,
                              ),
                            ],
                          ],
                        ),
                    ],
                  ),
                  if (_overview)
                    Positioned.fill(
                      child: TabOverview(
                        browser: _browser,
                        onDone: () => setState(() => _overview = false),
                        onPick: (tab) {
                          _browser.activate(tab);
                          setState(() => _overview = false);
                        },
                        onCloseLast: () {
                          final messenger = ScaffoldMessenger.of(context);
                          widget.route
                            ..closeOnExit(active)
                            ..closeWith = (tab) {
                              if (messenger.mounted) {
                                closeTabs(messenger, l10n, _browser, [tab]);
                              } else {
                                _browser.close(tab);
                              }
                            };
                          Navigator.of(context).pop();
                        },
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

/// 网页区域：当前标签页，左右滑时旁边那个标签页的截图从边上露出来。
class _Pages extends StatelessWidget {
  const _Pages({
    required this.browser,
    required this.swipe,
    required this.step,
    required this.onRetry,
  });

  final BrowserTabs browser;
  final Animation<double> swipe;
  final int step;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tab = browser.active!;
    final neighbor = step == 0 ? null : browser.neighbor(step);
    // 当前页在动画外面建好：滑动的每一帧只改位移，不重建 WebView。
    final current = Stack(
      fit: StackFit.expand,
      children: [
        TabView(key: ValueKey(tab.keepAlive), tab: tab, browser: browser),
        ListenableBuilder(
          listenable: tab,
          builder: (context, _) => switch (tab.error) {
            final error? => WebErrorView(
              tab: tab,
              error: error,
              onRetry: onRetry,
            ),
            null => const SizedBox.shrink(),
          },
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: swipe,
        child: current,
        builder: (context, current) {
          final dx = swipe.value;
          final width = constraints.maxWidth;
          return Stack(
            children: [
              Positioned.fill(
                child: Transform.translate(
                  offset: Offset(dx, 0),
                  child: current,
                ),
              ),
              if (neighbor != null && dx != 0)
                Positioned.fill(
                  child: Transform.translate(
                    offset: Offset(dx + step * width, 0),
                    child: TabSnapshot(tab: neighbor),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
