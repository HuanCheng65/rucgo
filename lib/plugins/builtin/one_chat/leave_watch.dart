import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/assistant.dart';

/// 看着用户什么时候离开 App、Remi 什么时候答完一问。
class LeaveWatch extends ConsumerStatefulWidget {
  const LeaveWatch({super.key, required this.onLeave, required this.onAnswered, required this.child});

  final VoidCallback onLeave;
  final VoidCallback onAnswered;
  final Widget child;

  @override
  ConsumerState<LeaveWatch> createState() => _LeaveWatchState();
}

class _LeaveWatchState extends ConsumerState<LeaveWatch> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: () => widget.onLeave());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(assistantChatProvider.select((s) => s.busy), (before, busy) {
      if (before == true && !busy) widget.onAnswered();
    });
    return widget.child;
  }
}
