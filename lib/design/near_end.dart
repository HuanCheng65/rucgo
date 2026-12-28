import 'package:flutter/widgets.dart';

/// 列表快翻到底时调一次 [onReach]，用来接着取下一页。放在滚动内容里，多半包着末尾那一块。
///
/// 内容不满一屏时一建出来就算到底：没有可滚的，等人滚动就永远等不到。
///
/// 正在取、取失败了、没有下一页了，调用处把 [onReach] 换成 null。失败后不能还给着：人停在
/// 底部不动，每次重建都会再取一次，一直失败一直取。
class RucNearEnd extends StatefulWidget {
  const RucNearEnd({super.key, required this.onReach, required this.child});

  final VoidCallback? onReach;
  final Widget child;

  @override
  State<RucNearEnd> createState() => _RucNearEndState();
}

class _RucNearEndState extends State<RucNearEnd> {
  /// 离底不到这么远就开始取，大半屏的内容够等下一页回来。
  static const _ahead = 600.0;

  ScrollableState? _scrollable;
  ScrollPosition? _position;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrollable = _scrollable = Scrollable.of(context);
    final position = scrollable.position;
    if (position == _position) return;
    _position?.removeListener(_schedule);
    _position = position..addListener(_schedule);
    _schedule();
  }

  @override
  void didUpdateWidget(RucNearEnd old) {
    super.didUpdateWidget(old);
    _schedule();
  }

  @override
  void dispose() {
    _position?.removeListener(_schedule);
    super.dispose();
  }

  /// 等这一帧排完再量：滚动的通知可能在排版途中发出，那时不能改状态，新内容的高度也还没算。
  void _schedule() {
    if (_scheduled || widget.onReach == null) return;
    _scheduled = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _scheduled = false;
        if (!mounted) return;
        if (_below() < _ahead) widget.onReach?.call();
      })
      ..ensureVisualUpdate();
  }

  /// 自己的底边在视口底边下面多远。不看滚动区还剩多少（extentAfter）：换一份列表时旧的还在
  /// 淡出，那时量到的是旧内容的高度，之后变短了也没有滚动来通知。
  double _below() {
    final box = context.findRenderObject()! as RenderBox;
    final view = _scrollable!.context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset(0, box.size.height)).dy - view.localToGlobal(Offset(0, view.size.height)).dy;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
