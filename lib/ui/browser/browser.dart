import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page_transitions.dart';
import '../../l10n/l10n.dart';
import 'browser_page.dart';
import 'tabs.dart';

/// 内置浏览器的标签页，整个应用一份。
///
/// 换身份、退出登录时 `AppRestart` 重建 ProviderScope，这里随之销毁：标签页全关、
/// 保活的原生页面一并交还平台，新身份不会看到上一个人开着的网页。
final browserProvider = Provider<BrowserTabs>((ref) {
  final tabs = BrowserTabs(release: InAppWebViewController.disposeKeepAlive);
  ref.onDispose(tabs.dispose);
  return tabs;
}, name: 'browser');

/// 在内置浏览器里打开一个网页，新开一个标签页；同一个地址已经开着就切过去。
///
/// 一律不跳出到系统浏览器：登录态在本应用的 WebView 里，跳出去等于让用户重登一次。
/// 用户自己要去系统浏览器时，菜单里有这一项。
///
/// 浏览器关掉或收起成浮窗时返回，调用方可以接着刷新自己的数据。
///
/// [refresh] 是在这个网页上办事会改动的数据（申请、报修、预约、余额）：离开浏览器时
/// 不管新不新鲜都重取一遍。
Future<void> openInApp(BuildContext context, Uri url, String title,
    {Iterable<ProviderOrFamily> refresh = const []}) {
  final container = ProviderScope.containerOf(context, listen: false);
  final browser = container.read(browserProvider);
  browser.open(url, title);
  browser.refreshOnLeave.addAll(refresh);
  // 浏览器已经在屏幕上（从它上面的某一页又点进来），切过去就够了；要重取的等离开
  // 浏览器时一起重取。
  if (browser.presented) return Future.value();
  browser.presented = true;
  return Navigator.of(context).push(BrowserRoute(browser)).whenComplete(() => _left(container, browser));
}

/// 从浮窗回到浏览器。
Future<void> returnToBrowser(BuildContext context, BrowserTabs browser) {
  final container = ProviderScope.containerOf(context, listen: false);
  browser.presented = true;
  return Navigator.of(context)
      .push(BrowserRoute(browser, fromPill: true))
      .whenComplete(() => _left(container, browser));
}

/// 用户按 × 关掉 [tabs]：说一声关了几个，提示条收走以前能撤销，收走了才真的放掉网页。
void closeTabs(ScaffoldMessengerState messenger, L10n l10n, BrowserTabs browser, Iterable<BrowserTab> tabs) {
  final closed = browser.closeUndoably(tabs);
  final bar = messenger.showRucSnackBar(
    l10n.webTabsClosed(closed.count),
    replace: true,
    action: SnackBarAction(label: l10n.actionUndo, onPressed: closed.restore),
  );
  unawaited(bar.closed.then((_) => closed.release()));
}

/// 离开了浏览器：重取在网页上可能改了的数据。
void _left(ProviderContainer container, BrowserTabs browser) {
  final stale = [...browser.refreshOnLeave];
  browser.refreshOnLeave.clear();
  for (final p in stale) {
    container.invalidate(p);
  }
}

/// 浏览器这一页的路由。
///
/// 平时与别的二级页一样横推进来、退回去，返回手势照样跟手预览。收起到浮窗是另一种
/// 退场：整页朝浮窗的位置缩小淡出；从浮窗回来时反过来，从那里长出来。两种退场共用
/// 一个路由，由 [collapse] 区分，所以收起与关闭在导航栈里是同一种「弹出」。
class BrowserRoute extends PageRoute<void> {
  BrowserRoute(this.browser, {this.fromPill = false});

  final BrowserTabs browser;

  /// 这一次是从浮窗打开的：进场从浮窗长出来。进场结束后复位，之后的返回手势照常。
  bool fromPill;

  bool _collapsing = false;

  /// 正在收起到浮窗，而不是关掉。
  bool get collapsing => _collapsing;

  BrowserTab? _closeOnExit;

  /// 收起到浮窗：弹出这一页，标签页都留着。
  void collapse() {
    _collapsing = true;
    navigator!.pop();
  }

  /// 关掉这个标签页：弹出这一页，退场动画放完再把标签页拿掉。退场途中拿掉的话，
  /// 正在退出去的这一页会先换成另一个标签页的内容。
  void closeOnExit(BrowserTab tab) => _closeOnExit = tab;

  /// 换掉退场以后关标签页的办法：总览里按 × 关掉最后一个的，也要能撤销。
  void Function(BrowserTab tab)? closeWith;

  @override
  void dispose() {
    final closing = _closeOnExit;
    // 路由在导航器整理历史时销毁，那时不能让外壳上的浮窗跟着重建，放到下一个
    // 微任务里改。
    //
    // 换身份时 AppRestart 连同 ProviderScope 一起拆掉，标签页已经随 provider 关完，
    // 这里就什么都不用做了。
    scheduleMicrotask(() {
      if (browser.disposed) return;
      if (closing != null) (closeWith ?? browser.close)(closing);
      browser.presented = false;
    });
    super.dispose();
  }

  @override
  bool get opaque => true;

  @override
  bool get maintainState => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  static const _push = RucPageTransitionsBuilder();

  @override
  Duration get transitionDuration =>
      fromPill ? Motion.page : _push.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      _collapsing ? Motion.page : _push.reverseTransitionDuration;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => BrowserPage(route: this);

  @override
  TickerFuture didPush() {
    final future = super.didPush();
    future.whenComplete(() {
      fromPill = false;
      // 换回平常的转场：侧滑返回、预测性返回都在那一套里。
      if (isActive) changedInternalState();
    });
    return future;
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final toPill = _collapsing && animation.status == AnimationStatus.reverse;
    if (fromPill || toPill) {
      return _PillTransition(
        animation: animation,
        reduced: Motion.reduced(context),
        child: child,
      );
    }
    return Theme.of(context).pageTransitionsTheme
        .buildTransitions(this, context, animation, secondaryAnimation, child);
  }
}

/// 收起与回来：整页以浮窗所在的底部中间为原点缩放，同时淡出淡入、四角变圆。
///
/// 减少动态效果时只淡入淡出，不缩放。
class _PillTransition extends StatefulWidget {
  const _PillTransition({
    required this.animation,
    required this.reduced,
    required this.child,
  });

  final Animation<double> animation;
  final bool reduced;
  final Widget child;

  @override
  State<_PillTransition> createState() => _PillTransitionState();
}

class _PillTransitionState extends State<_PillTransition> {
  late CurvedAnimation _curved;
  late CurvedAnimation _fade;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  void _bind() {
    _curved = CurvedAnimation(
      parent: widget.animation,
      curve: Motion.pageCurve,
      reverseCurve: Motion.backCurve,
    );
    _fade = CurvedAnimation(
      parent: widget.animation,
      curve: const Interval(0, 0.6, curve: Curves.easeOut),
      reverseCurve: const Interval(0.3, 1, curve: Curves.easeIn),
    );
  }

  void _unbind() {
    _curved.dispose();
    _fade.dispose();
  }

  @override
  void didUpdateWidget(_PillTransition old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    _unbind();
    _bind();
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.reduced) return FadeTransition(opacity: _fade, child: widget.child);
    return AnimatedBuilder(
      animation: _curved,
      builder: (context, child) {
        final t = _curved.value;
        final radius = 40 * (1 - t);
        return FadeTransition(
          opacity: _fade,
          child: Transform.scale(
            scale: 0.2 + 0.8 * t,
            alignment: const Alignment(0, 0.82),
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(radius),
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}
