import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;

import 'motion.dart';

/// 页面转场：从右边推进来、退回右边，底下那页往左让出三分之一。
///
/// 返回手势跟手：安卓 14 起，系统返回手势划的过程中会一路报进度（预测性返回）。
/// 划的时候当前页只往右让一小段（最多 [_reach] 屏宽），底下那页露出一条边，够看
/// 清退回哪一页又不分心；松手时系统说返回就从那里接着退完，说取消就弹回来。点返
/// 回键、按系统的三键返回仍是一段完整的退出动画。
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
        child: _Dimmed(
          route: route,
          secondaryAnimation: secondaryAnimation,
          child: _base.buildTransitions(
              route, context, animation, secondaryAnimation, child),
        ),
      );
}

/// 被新页面盖住的那页压暗多少：浅色一层薄的，深色底本来就暗，要更重才看得出。
const _dimLight = 0.12;
const _dimDark = 0.40;

/// 底下那页随上面一页推进来逐渐压暗，退回时逐渐亮回来，层级一眼看得出。
///
/// 跟着 [secondaryAnimation] 走：手势中线性跟手（返回手势只露一条边时，那条边
/// 是暗的，松手才亮回来），平时用和横推同一条曲线，压暗和位移同步。
class _Dimmed extends StatefulWidget {
  const _Dimmed({
    required this.route,
    required this.secondaryAnimation,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_Dimmed> createState() => _DimmedState();
}

class _DimmedState extends State<_Dimmed> {
  late CurvedAnimation _curved = _curve();

  CurvedAnimation _curve() => CurvedAnimation(
        parent: widget.secondaryAnimation,
        curve: Curves.linearToEaseOut,
        reverseCurve: Curves.easeInToLinear,
      );

  @override
  void didUpdateWidget(_Dimmed old) {
    super.didUpdateWidget(old);
    if (old.secondaryAnimation != widget.secondaryAnimation) {
      _curved.dispose();
      _curved = _curve();
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final gesture = widget.route.navigator?.userGestureInProgress ?? false;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: FadeTransition(
              opacity: gesture ? widget.secondaryAnimation : _curved,
              child: ColoredBox(
                color: Colors.black.withValues(alpha: dark ? _dimDark : _dimLight),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 把系统的预测性返回手势接到 [route] 的转场进度上。
class _PredictiveBack extends StatefulWidget {
  const _PredictiveBack({required this.route, required this.child});

  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_PredictiveBack> createState() => _PredictiveBackState();
}

/// 手势划到底时当前页让出的屏宽比例。
const _reach = 1 / 6;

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
    route.handleStartBackGesture(progress: 1 - _reach * backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_tracking) return;
    widget.route.handleUpdateBackGestureProgress(
        progress: 1 - _reach * backEvent.progress);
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
    // 剩下的路按转场令牌走：一出手就快、减速出屏。照默认的线性倒放，五百毫秒匀速
    // 挪大半屏，显得拖沓。
    final duration = Motion.of(context, Motion.page);
    // ignore: invalid_use_of_protected_member
    final controller = route.controller;
    if (controller != null && controller.value > 0) {
      if (duration == Duration.zero) {
        controller.value = 0;
      } else {
        controller.animateBack(0, duration: duration, curve: Motion.pageCurve);
      }
    }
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
