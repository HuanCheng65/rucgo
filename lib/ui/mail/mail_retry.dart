import 'dart:async';

import 'package:flutter/widgets.dart';

/// 连不上邮箱时隔一阵自己再试，不等用户来点「重试」。
///
/// 收发邮件不经过 `requestLog`，网络回来了没有别处会告诉这里，只能自己试：先密后疏，在后台时停下，
/// 回到前台马上试一次。授权码失效这类要用户处理的不归这里。
class MailRetry {
  /// [_work] 再试一次，返回是不是还连不上。
  MailRetry(this._work) {
    _lifecycle = AppLifecycleListener(onHide: _pause, onResume: _resume);
  }

  static const _waits = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
  ];

  final Future<bool> Function() _work;
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  int _attempts = 0;
  bool _wanted = false;
  bool _running = false;
  bool _foreground = true;
  bool _disposed = false;

  /// 连不上了。已经在等下一次的不重来。
  void start() {
    _wanted = true;
    _schedule();
  }

  /// 连上了，或者不再需要。
  void stop() {
    _wanted = false;
    _attempts = 0;
    _timer?.cancel();
    _timer = null;
  }

  void _schedule() {
    if (_disposed || !_wanted || _running || !_foreground || _timer != null) return;
    _timer = Timer(_waits[_attempts.clamp(0, _waits.length - 1)], _try);
  }

  Future<void> _try() async {
    _timer?.cancel();
    _timer = null;
    if (_disposed || !_wanted || _running) return;
    _running = true;
    _attempts++;
    try {
      final again = await _work();
      if (!again) stop();
    } finally {
      _running = false;
    }
    _schedule();
  }

  void _pause() {
    _foreground = false;
    _timer?.cancel();
    _timer = null;
  }

  void _resume() {
    _foreground = true;
    _attempts = 0;
    if (_wanted) unawaited(_try());
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _lifecycle.dispose();
  }
}
