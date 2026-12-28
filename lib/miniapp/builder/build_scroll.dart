/// 制作页对话的滚动：停在最下面时，内容长高、输入条或键盘占去高度，都在排版的这一帧里跟上，
/// 不等排完再滚。新来的一条自己展开，整列就跟着匀匀地往上走。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/tokens.dart';

class BuildScroll extends ScrollController {
  /// 跟着最新的走。用户往上翻就不跟，翻回最下面接着跟。
  bool get follow => _follow;
  bool _follow = true;

  /// 用户点开了一段看：先停下不跟，收起再接着。途中自己翻过的不算。
  bool _paused = false;

  bool _gliding = false;
  int _fingers = 0;

  void reading(bool open) {
    if (open) {
      _paused = _paused || _follow;
      _follow = false;
    } else if (_paused) {
      _paused = false;
      _follow = true;
    }
  }

  /// 用户刚发了一句：不管翻到哪，都回到最下面。
  void resume() {
    _follow = true;
    _paused = false;
  }

  /// 在跟着、又不在最下面：滚过去，[now] 为真时直接到。已经在最下面的由排版自己跟，不用滚。
  Future<void> catchUp(BuildContext context, {bool now = false}) async {
    if (!_follow || _gliding || !hasClients) return;
    if (now || Motion.reduced(context)) return jumpTo(position.maxScrollExtent);
    _gliding = true;
    // 滚的途中又长高了：到了再接着滚，不在半路重新起步。
    while (_follow && _fingers == 0 && hasClients && position.extentAfter > 0.5) {
      await animateTo(position.maxScrollExtent, duration: Motion.enter, curve: Motion.enterCurve);
    }
    _gliding = false;
  }

  void _notice(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _follow = _paused = false;
    } else if (n is ScrollEndNotification && !_gliding && !_paused && n.metrics.extentAfter <= Gap.xl) {
      _follow = true;
    }
  }

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _BuildPosition(this, physics: physics, context: context, oldPosition: oldPosition);
}

/// 包在列表外面：听用户什么时候自己翻、手指在不在上面。
class BuildScrollArea extends StatelessWidget {
  const BuildScrollArea({super.key, required this.scroll, required this.child});

  final BuildScroll scroll;
  final Widget child;

  void _up(BuildContext context) {
    if (scroll._fingers > 0) scroll._fingers--;
    // 按着的时候没跟，松手补上。
    if (scroll._fingers == 0) unawaited(scroll.catchUp(context));
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => scroll._fingers++,
    onPointerUp: (_) => _up(context),
    onPointerCancel: (_) => _up(context),
    child: NotificationListener<ScrollNotification>(
      onNotification: (n) {
        // 回答里的表格自己横着滚，不算。
        if (n.depth == 0) scroll._notice(n);
        return false;
      },
      child: child,
    ),
  );
}

class _BuildPosition extends ScrollPositionWithSingleContext {
  _BuildPosition(this.scroll, {required super.physics, required super.context, super.oldPosition});

  final BuildScroll scroll;

  /// 这一次排版要不要贴着最下面，排之前定好：排的途中内容已经变了，看不出原来在不在底。
  bool _pin = false;

  /// 底有多深要排到了才准，一次排版里最多改这么多回。
  int _tries = 0;

  @override
  bool applyViewportDimension(double viewportDimension) {
    _tries = 0;
    _pin = scroll._follow &&
        scroll._fingers == 0 &&
        (!hasContentDimensions || (activity is IdleScrollActivity && pixels >= maxScrollExtent - 1));
    return super.applyViewportDimension(viewportDimension);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (!_pin || _tries >= 4 || (maxScrollExtent - pixels).abs() < 0.5) {
      return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
    }
    _tries++;
    correctPixels(maxScrollExtent);
    super.applyContentDimensions(minScrollExtent, maxScrollExtent);
    return false;
  }
}
