import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;

/// 页面转场：从右边推进来、退回右边，底下那页往左让出三分之一。
///
/// 返回手势跟手：安卓 14 起，系统返回手势划的过程中会一路报进度（预测性返回）。
/// 这里把进度直接交给页面转场，划到哪页面就退到哪，看得见底下是哪一页；松手时
/// 系统说返回就退完，说取消就弹回来。点返回键、按系统的三键返回仍是一段完整的退
/// 出动画。
///
/// 转场本身照用 [CupertinoPageTransitionsBuilder]：手势进行中它按线性跟手，平时
/// 按自己的曲线走；左边缘往右划的那个返回手势它也自带，给不用手势导航的人。
class RucPageTransitionsBuilder extends PageTransitionsBuilder {
  const RucPageTransitionsBuilder();

  static const _base = CupertinoPageTransitionsBuilder();

  @override
  Duration get transitionDuration => _base.transitionDuration;

  @override
  Duration get reverseTransitionDuration => _base.reverseTransitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      _PredictiveBack(
        route: route,
        child: _base.buildTransitions(
            route, context, animation, secondaryAnimation, child),
      );
}

/// 把系统的预测性返回手势接到 [route] 的转场进度上。
class _PredictiveBack extends StatefulWidget {
  const _PredictiveBack({required this.route, required this.child});

  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_PredictiveBack> createState() => _PredictiveBackState();
}

class _PredictiveBackState extends State<_PredictiveBack>
    with WidgetsBindingObserver {
  /// 这一次手势是不是归这一页。
  bool _tracking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final route = widget.route;
    // 只有最上面那页、而且允许手势返回时才接；按键返回不是手势，交给普通的退出。
    if (backEvent.isButtonEvent || !route.isCurrent || !route.popGestureEnabled) {
      return false;
    }
    _tracking = true;
    route.handleStartBackGesture(progress: 1 - backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_tracking) return;
    widget.route.handleUpdateBackGestureProgress(progress: 1 - backEvent.progress);
  }

  @override
  void handleCancelBackGesture() {
    if (!_tracking) return;
    _tracking = false;
    widget.route.handleCancelBackGesture();
  }

  /// 系统说返回：从手势停下的地方接着退完。
  ///
  /// 不用 [TransitionRoute.handleCommitBackGesture]：它在退出时把进度先拨回满格再
  /// 倒着放，配安卓自己那套缩小的转场没事，配这里的横推就是页面先跳回原位再滑走。
  @override
  void handleCommitBackGesture() {
    if (!_tracking) return;
    _tracking = false;
    final route = widget.route;
    final navigator = route.navigator;
    if (navigator == null) return;
    if (route.isCurrent) navigator.pop();
    final animation = route.animation;
    if (animation == null || !animation.isAnimating) {
      navigator.didStopUserGesture();
      return;
    }
    // 手势结束的标记等页面退完再撤：转场在手势中按线性走，撤早了剩下那段会换
    // 成曲线，中途顿一下。
    late final AnimationStatusListener done;
    done = (status) {
      if (status.isAnimating) return;
      animation.removeStatusListener(done);
      navigator.didStopUserGesture();
    };
    animation.addStatusListener(done);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
