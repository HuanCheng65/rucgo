import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../design/motion.dart';
import '../../../voice/voice_session.dart';
import '../remi.dart';
import '../voice_widgets.dart' show voiceMood;

/// 对话页上的 Remi：空页的大 Remi 与标题里的小 Remi，什么时候打招呼，大的怎么飞进标题。
class ChatRemi extends ChangeNotifier {
  ChatRemi({required this.vsync, required this.context, required this.large});

  final TickerProvider vsync;

  /// 这一页，已经拆掉了为空。
  final BuildContext? Function() context;

  /// 此刻打招呼的是不是大 Remi。
  final bool Function() large;

  final heroKey = GlobalKey();
  final titleKey = GlobalKey();

  int heroGreetings = 0;
  int titleGreetings = 0;

  /// 正在飞：两处的 Remi 都藏起来，只画飞着的那一个。
  bool get flying => _flying;
  bool _flying = false;

  AnimationController? _flight;
  OverlayEntry? _entry;
  Animation<double>? _entrance;

  /// 页面展开完了打一次招呼。
  void enter(Animation<double>? page) {
    if (_entrance != null) return;
    final entrance = _entrance = page ?? kAlwaysCompleteAnimation;
    if (entrance.isCompleted) {
      SchedulerBinding.instance.addPostFrameCallback((_) => greet());
    } else {
      entrance.addStatusListener(_entered);
    }
  }

  void _entered(AnimationStatus status) {
    if (!status.isCompleted) return;
    _entrance!.removeStatusListener(_entered);
    greet();
  }

  void greet() {
    if (context() == null) return;
    large() ? heroGreetings++ : titleGreetings++;
    notifyListeners();
  }

  /// 大 Remi 缩小飞到 [to]（不给就是标题里那个）：在原处盖上一个一样的，量到落点以后飞过去，
  /// 落地再把那一个露出来。减少动态效果时不飞，直接出现。
  void fly({GlobalKey? to}) {
    final context = this.context();
    final target = to ?? titleKey;
    final from = _rectOf(heroKey);
    if (context == null || from == null || _flight != null || Motion.reduced(context)) return;
    final controller = _flight = AnimationController(vsync: vsync, duration: Motion.page);
    final curve = CurvedAnimation(parent: controller, curve: Motion.pageCurve);
    Rect? landing;
    final entry = OverlayEntry(
      builder: (_) => AnimatedBuilder(
        animation: curve,
        builder: (_, _) {
          // 落点每帧重量一次：标题跟着内容走，飞的途中也可能挪动。
          landing = _rectOf(target) ?? landing;
          final r = Rect.lerp(from, landing ?? from, curve.value)!;
          return Positioned.fromRect(rect: r, child: IgnorePointer(child: Remi(size: r.width)));
        },
      ),
    );
    Overlay.of(context).insert(_entry = entry);
    _flying = true;
    notifyListeners();
    void land() {
      if (_flight != controller) return;
      entry.remove();
      curve.dispose();
      controller.dispose();
      _flight = null;
      _entry = null;
      _flying = false;
      if (this.context() != null) notifyListeners();
    }

    // 标题这时刚开始淡入，等它排好版再量。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      landing = this.context() == null ? null : _rectOf(target);
      if (landing == null) return land();
      controller.forward().whenComplete(land);
    });
  }

  static Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  void dispose() {
    _entrance?.removeStatusListener(_entered);
    _entry?.remove();
    _flight?.dispose();
    _flight = null;
    super.dispose();
  }
}

/// 跟着语音输入换状态的 Remi：说话时在听（随音量缩放），识别时在想。
class VoiceRemi extends StatelessWidget {
  const VoiceRemi({super.key, required this.size, required this.greetings, required this.voice, required this.meter});

  final double size;
  final int greetings;
  final VoiceSession voice;
  final ValueListenable<double> meter;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: voice,
        builder: (context, _) => Remi(size: size, greetings: greetings, mood: voiceMood(voice), level: meter),
      );
}
