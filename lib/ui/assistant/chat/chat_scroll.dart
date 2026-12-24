import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../design/motion.dart';
import '../../../design/tokens.dart';

/// 对话页的滚动：刚发出的一问停在顶栏下面，回答长过可见区时跟着往下走，往上翻着看时不打扰。
///
/// 位置靠每帧量一眼；没事可量了就停，页面不能一直闲不下来。量在这一帧排完版以后：帧开头的
/// 时候，刚发出的那一问还没建出来。
class ChatScroll {
  ChatScroll({
    required TickerProvider vsync,
    required this.context,
    required this.topLine,
    required this.busy,
    this.onMeasured,
  }) {
    _ticker = vsync.createTicker((_) => SchedulerBinding.instance.addPostFrameCallback((_) => _measure()));
    controller.addListener(_measure);
  }

  /// 这一页，已经拆掉了为空。
  final BuildContext? Function() context;

  /// 停在顶上的那一条的上沿。
  final double Function() topLine;

  /// 还在回答：一直量着。
  final bool Function() busy;

  /// 量过一遍、没有要跳的地方。
  final void Function(ScrollPosition position)? onMeasured;

  final controller = ScrollController();

  /// 最后一问那块，发出后要把它停在顶栏下面。
  final anchorKey = GlobalKey();

  /// 列表末尾补的那段留白，它的上沿就是内容的下沿。
  final endKey = GlobalKey();

  /// 末尾补多少留白：最后一问连同回答不够一屏时，补足到这一问能停在顶栏下面。
  final spacer = ValueNotifier<double>(0);

  /// 最新的内容在视线以下、而且没在跟着走：显示「回到最新」。
  final behind = ValueNotifier<bool>(false);

  /// 列表底部要让出的高度：输入条、它上方的建议行与手势条或键盘。页面每次排的时候给。
  double reserved = 0;

  /// 末尾有没有补那段留白（[spacer]）。页面每次排的时候给。
  bool padded = true;

  late final Ticker _ticker;
  int _quietFrames = 0;

  /// 停在最新一问上：回答长过可见区时跟着往下走。用户自己一拖就不再跟。
  bool _follow = false;

  /// 刚发出一问，等量好留白以后把它滚到顶上。
  bool _anchorPending = false;

  /// 滚到最新的地方。
  bool _endPending = false;

  /// 正在跟着往下走的那一段还没走完。
  bool _following = false;

  /// 上次量的时候底下占了多少。
  double _reservedAt = 0;

  /// 底下一下子多占了一块，滚上去要有过程，见 [aimAgain]。
  bool _glide = false;

  /// 第几趟滚动：半路改了目的地的，前一趟结束时不算数。
  int _run = 0;

  void wake() {
    _quietFrames = 0;
    if (!_ticker.isActive) _ticker.start();
  }

  /// 直接到最新的地方。
  void toEnd() {
    _endPending = true;
    wake();
  }

  /// 跟着最新的走。[anchor] 是刚发出一问：把它推到顶上。
  void follow({bool anchor = false}) {
    _follow = true;
    _anchorPending = anchor;
    wake();
  }

  /// 底下的地方变了：正滚着的，从此刻的位置改滚到新的最下面，不等这一趟停了再起步。
  void aimAgain() {
    _run++;
    _following = false;
    _glide = true;
    wake();
  }

  /// 不再跟着最新的走。
  void release() {
    _follow = false;
    _anchorPending = false;
  }

  /// 换了一段对话：从头来。
  void restart() {
    _follow = false;
    spacer.value = 0;
  }

  /// 「回到最新」。
  void toLatest() {
    final context = this.context();
    final end = topOf(endKey);
    if (context == null || end == null) return;
    follow();
    behind.value = false;
    _animate(context, controller.position.pixels + end - (MediaQuery.sizeOf(context).height - reserved), Motion.page);
  }

  /// 直接跳到 [key] 那一条，停在顶上。还没排出来的跳不过去，为假。
  bool jumpTo(GlobalKey key) {
    final at = topOf(key);
    if (at == null) return false;
    final p = controller.position;
    p.jumpTo((p.pixels + at - topLine()).clamp(p.minScrollExtent, p.maxScrollExtent));
    wake();
    return true;
  }

  static double? topOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero).dy;
  }

  void _animate(BuildContext context, double to, Duration duration) {
    final p = controller.position;
    final target = to.clamp(p.minScrollExtent, p.maxScrollExtent);
    if (Motion.reduced(context) || duration == Duration.zero) {
      p.jumpTo(target);
      return;
    }
    _following = true;
    final run = ++_run;
    p.animateTo(target, duration: duration, curve: Motion.pageCurve).whenComplete(() {
      if (run == _run) _following = false;
    });
  }

  /// 量一遍：补多少留白、要不要跟着往下走、要不要给「回到最新」。
  void _measure() {
    final context = this.context();
    if (context == null || !controller.hasClients) return;
    final end = topOf(endKey);
    if (end == null) return;
    final top = topLine();
    final bottom = MediaQuery.sizeOf(context).height - reserved;
    final anchor = topOf(anchorKey);
    if (anchor != null && padded) {
      final need = math.max(0.0, bottom - top - (end - anchor));
      if ((need - spacer.value).abs() > 0.5) {
        spacer.value = need;
        // 留白变了，等这一帧排好再滚。
        _quietFrames = 0;
        return;
      }
    }
    final p = controller.position;
    if (_endPending) {
      _endPending = false;
      p.jumpTo(p.maxScrollExtent);
      return;
    }
    if (_anchorPending && anchor != null) {
      _anchorPending = false;
      _animate(context, p.pixels + anchor - top, Motion.page);
      return;
    }
    onMeasured?.call(p);
    final overflow = end - bottom;
    final grown = reserved - _reservedAt;
    _reservedAt = reserved;
    if (_follow && overflow > 0 && !_following && !_anchorPending && !_glide && grown > 0 && overflow <= grown + 1) {
      // 输入条、键盘在长高：它们自己就是逐帧的，贴着走。
      p.jumpTo(math.min(p.pixels + overflow, p.maxScrollExtent));
    } else if (_follow && overflow > 1 && !_following && !_anchorPending) {
      _glide = false;
      _animate(context, p.pixels + overflow, Motion.enter);
    }
    behind.value = !_follow && overflow > Gap.xl;
    if (!busy() && !_following && !_anchorPending && ++_quietFrames > 30) _ticker.stop();
  }

  void dispose() {
    _ticker.dispose();
    controller.dispose();
    spacer.dispose();
    behind.dispose();
  }
}
