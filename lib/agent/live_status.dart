/// 写应用、单独办事、Remi 回答时通知栏里那条「进行中」（原型 v7 的通知几屏）。
///
/// 模型在跑时一直挂着一条进行中的通知，原生那边同时开着前台服务：黑屏、切走以后进程不被
/// 冻住，请求不断。安卓 16 起按 Live Updates 发（状态栏胶囊、锁屏、分段进度），原生那边在
/// packages/rucgo_device 的 LiveNotes.kt。
///
/// 写应用：有待办时一段一个步骤，胶囊写「2/4」；模型提问时胶囊写「待回答」，选项不超过三个
/// 直接做成按钮；断网重试时进度暗下去。做完、出错时，App 不在前台就换成一条普通通知（做完带
/// 「预览」「添加」），在前台就直接撤掉。
///
/// Remi 与单独办的事：没有步骤，用不定进度，正文写正在查什么。单独办的事、写应用办完后，结果告诉用户
/// 以前仍算进行中：这时停了服务，App 在后台就不能再起。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../reminders/reminder_plan.dart';

/// 一条通知的样子，原样交给原生（字段与 LiveNotes.kt 的 LiveSpec 对应）。
@immutable
class LiveNote {
  const LiveNote({
    required this.key,
    required this.title,
    required this.text,
    required this.target,
    this.chip,
    this.ongoing = true,
    this.segments = 0,
    this.done = 0,
    this.indeterminate = false,
    this.paused = false,
    this.alert = false,
    this.actions = const [],
  });

  final int key;
  final String title;
  final String text;

  /// 点通知本身去哪。
  final ReminderTarget target;

  /// 状态栏胶囊上的短字。
  final String? chip;
  final bool ongoing;
  final int segments;
  final int done;
  final bool indeterminate;
  final bool paused;

  /// 响一下（等回答、做完了）。
  final bool alert;
  final List<LiveButton> actions;

  Map<String, Object?> toMap() => {
        'key': key,
        'title': title,
        'text': text,
        'chip': chip,
        'ongoing': ongoing,
        'segments': segments,
        'done': done,
        'indeterminate': indeterminate,
        'paused': paused,
        'alert': alert,
        'target': target.encode(),
        'actions': [for (final a in actions) a.toMap()],
      };

  @override
  bool operator ==(Object other) => other is LiveNote && mapEquals(_flat(other), _flat(this));

  static Map<String, Object?> _flat(LiveNote n) => {
        ...n.toMap(),
        'actions': n.actions.map((a) => '${a.id}|${a.label}|${a.open}').join(','),
      };

  @override
  int get hashCode => Object.hash(key, title, text, chip, done, segments, paused, alert);
}

/// 通知上的按钮。[open]：点了打开 App（按钮编号随去向交回），否则在后台交给 [LiveChannel.actions]。
@immutable
class LiveButton {
  const LiveButton(this.id, this.label, {this.open = false});

  final String id;
  final String label;
  final bool open;

  Map<String, Object?> toMap() => {'id': id, 'label': label, 'open': open};
}

/// 点开通知（或打开 App 的按钮）：去向与按钮编号（点的是通知本身时为空）。
class LiveTap {
  const LiveTap(this.target, this.key, this.action);

  final ReminderTarget target;
  final int key;
  final String? action;
}

/// 与原生那边的接口。测试里换成假的。
abstract interface class LiveChannel {
  Future<void> show(LiveNote note);
  Future<void> end(int key);

  /// 不打开 App 的按钮：（键，按钮编号）。
  Stream<(int, String)> get actions;

  /// 点开通知、打开 App 的按钮。
  Stream<LiveTap> get taps;

  /// 冷启动的那次点开，取一次就清掉。
  Future<LiveTap?> takeLaunchTap();
}

/// 走方法通道 rucgo/live。不是安卓时什么都不做。
class PlatformLive implements LiveChannel {
  PlatformLive() {
    if (!_android) return;
    _channel.setMethodCallHandler((call) async {
      final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
      switch (call.method) {
        case 'action':
          _actions.add(((args['key']! as num).toInt(), args['action']! as String));
        case 'tap':
          if (_tapOf(args) case final tap?) _taps.add(tap);
      }
    });
    unawaited(_channel.invokeMethod<void>('channels', {'progress': '进行中', 'result': '完成提醒'}).catchError((_) {}));
  }

  static const _channel = MethodChannel('rucgo/live');
  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final _actions = StreamController<(int, String)>.broadcast();
  final _taps = StreamController<LiveTap>.broadcast();

  @override
  Stream<(int, String)> get actions => _actions.stream;

  @override
  Stream<LiveTap> get taps => _taps.stream;

  static LiveTap? _tapOf(Map<String, Object?> args) {
    final target = args['target'];
    if (target is! String) return null;
    try {
      return LiveTap(ReminderTarget.decode(target), (args['key'] as num?)?.toInt() ?? -1, args['action'] as String?);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> show(LiveNote note) async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('show', note.toMap());
    } on Exception catch (e) {
      // 没有原生那边（测试、桌面调试）或系统拒绝：不影响制作本身。
      debugPrint('进行中通知发不出：$e');
    }
  }

  @override
  Future<void> end(int key) async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('end', {'key': key});
    } on Exception catch (e) {
      debugPrint('进行中通知撤不掉：$e');
    }
  }

  @override
  Future<LiveTap?> takeLaunchTap() async {
    if (!_android) return null;
    try {
      final args = await _channel.invokeMethod<Map<Object?, Object?>>('takeLaunchTap');
      return args == null ? null : _tapOf(args.cast<String, Object?>());
    } on Exception {
      return null;
    }
  }
}

/// 一类会跑很久的事（一个制作、单独办的一件、Remi 的一问）在通知栏的那一条：只在样子变了时才发，
/// 等回答太久就不再常驻。
class LiveSlot {
  LiveSlot(this.channel, this.key, {this.waitLimit = const Duration(minutes: 10), bool Function()? foreground})
      : _foreground = foreground ?? _appInForeground;

  final LiveChannel channel;
  final int key;

  /// 等回答超过这么久，换成普通通知、停掉前台服务：用户多半是放下手机走了。
  final Duration waitLimit;
  final bool Function() _foreground;

  LiveNote? _shown;
  bool _active = false;
  Timer? _waiting;

  static bool _appInForeground() {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  bool get foreground => _foreground();

  /// 进行中（或等回答）的样子。
  void working(LiveNote note) {
    assert(note.ongoing);
    _active = true;
    if (note.alert) {
      _waiting ??= Timer(waitLimit, () {
        final shown = _shown;
        if (shown == null) return;
        _put(LiveNote(
          key: key,
          title: shown.title,
          text: shown.text,
          target: shown.target,
          ongoing: false,
          actions: shown.actions,
        ));
        _active = false;
      });
    } else {
      _waiting?.cancel();
      _waiting = null;
    }
    _put(note);
  }

  /// 结束了：[result] 不为空且 App 不在前台时换成那条普通通知，否则撤掉。
  void finished([LiveNote? result]) {
    _waiting?.cancel();
    _waiting = null;
    if (!_active && _shown == null) return;
    _active = false;
    if (result != null && !foreground) {
      _put(result);
    } else {
      _shown = null;
      unawaited(channel.end(key));
    }
  }

  void _put(LiveNote note) {
    if (note == _shown) return;
    _shown = note;
    unawaited(channel.show(note));
  }

  void dispose() {
    _waiting?.cancel();
  }
}
