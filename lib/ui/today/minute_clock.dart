import 'dart:async';

import 'package:flutter/widgets.dart';

/// 仅在前台且所在分支可见（[TickerMode] 开启）时按整分钟触发回调的轻量时钟。
///
/// 避免首页的「此刻」「建议」「磁贴网格」各自常驻独立的 [Timer.periodic] 在切走标签
/// 页或应用退入后台后仍每分钟唤醒 Dart 事件循环。
class ForegroundMinuteClock {
  ForegroundMinuteClock(this._onTick) {
    _lifecycle = AppLifecycleListener(
      onHide: _pause,
      onPause: _pause,
      onShow: _resume,
      onResume: _resume,
    );
  }

  final VoidCallback _onTick;
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _visible = false;
  bool _foreground = true;
  bool _disposed = false;
  DateTime? _lastTick;

  /// 在 [State.didChangeDependencies] 中调用，同步当前分支的 [TickerMode]。
  void syncVisibility(BuildContext context) {
    final visible = TickerMode.valuesOf(context).enabled;
    if (_visible == visible) return;
    _visible = visible;
    if (_visible && _foreground) {
      _arm();
    } else {
      _stop();
    }
  }

  void _pause() {
    _foreground = false;
    _stop();
  }

  void _resume() {
    final wasBackground = !_foreground;
    _foreground = true;
    if (_disposed || !_visible) return;
    if (wasBackground && (_lastTick == null || DateTime.now().difference(_lastTick!) >= const Duration(minutes: 1))) {
      _lastTick = DateTime.now();
      _onTick();
    }
    _arm();
  }

  void _arm() {
    if (_disposed || _timer != null || !_visible || !_foreground) return;
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_disposed || !_visible || !_foreground) return;
      _lastTick = DateTime.now();
      _onTick();
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _disposed = true;
    _stop();
    _lifecycle.dispose();
  }
}
