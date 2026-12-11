import 'dart:developer' show Timeline;
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'render_switches.dart';

/// 记录每一帧的构建、栅格化耗时，和页面推入、退出、切换标签这些事件，排查卡顿用。
///
/// 只在调试页打开以后才记；不落盘，App 关掉就没了。帧时间用 [FrameTiming]，release
/// 包里也有，所以用户手上的正式包就能量。事件时间取 [Timeline.now]，和引擎给帧打的
/// 时间戳是同一个单调时钟（安卓上都是 CLOCK_MONOTONIC），可以直接对齐。
class FrameRecorder extends ChangeNotifier {
  FrameRecorder._() {
    for (final (name, n) in _switches) {
      n.addListener(() => mark('开关 $name${n.value ? '开' : '关'}'));
    }
  }

  static final _switches = [
    ('渐进模糊', DebugRender.blur),
    ('高画质玻璃', DebugRender.premiumGlass),
    ('透镜高画质', DebugRender.premiumLens),
    ('玻璃幻影', DebugRender.frostGhost),
    ('玻璃共用', DebugRender.glassSharing),
  ];

  /// 调试开关此刻的状态，写进报告。
  static String _switchState() => [for (final (name, n) in _switches) '$name${n.value ? '开' : '关'}'].join('，');

  static final instance = FrameRecorder._();

  /// 最多留这么多帧，满了丢最早的。120Hz 连续动约四分钟。
  static const _maxFrames = 30000;

  /// 事件后这么久以内的帧算在这个事件头上（转场 360 毫秒，再留些余量）。
  static const _eventWindowUs = 700000;

  final _frames = <_Frame>[];
  final _events = <_Event>[];
  bool _recording = false;
  int? _startedUs;
  int? _lastFrameUs;

  /// 收到帧时间时，最后一帧画完到现在过了多久。几到几百毫秒说明两边时钟对得上。
  int? _callbackLagUs;

  bool get recording => _recording;
  int get frameCount => _frames.length;

  /// 从开始记录到最后一帧经过的秒数。
  int get seconds {
    final start = _startedUs;
    final end = _lastFrameUs ?? start;
    if (start == null || end == null) return 0;
    return ((end - start) / 1e6).round();
  }

  /// 接到 MaterialApp 的 navigatorObservers 上，推入、退出页面时打点。
  late final NavigatorObserver observer = _RouteMarker(this);

  set recording(bool value) {
    if (value == _recording) return;
    _recording = value;
    if (value) {
      _startedUs ??= Timeline.now;
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } else {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    }
    notifyListeners();
  }

  void clear() {
    _frames.clear();
    _events.clear();
    _startedUs = _recording ? Timeline.now : null;
    _lastFrameUs = null;
    notifyListeners();
  }

  /// 记一个事件，比如「切到标签 2」。没在记录时什么也不做。
  void mark(String label) {
    if (!_recording) return;
    _events.add(_Event(Timeline.now, label));
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _frames.add(_Frame(
        start: t.timestampInMicroseconds(FramePhase.buildStart),
        build: t.buildDuration.inMicroseconds,
        raster: t.rasterDuration.inMicroseconds,
        total: t.totalSpan.inMicroseconds,
        switches: _switchState(),
      ));
      _lastFrameUs = t.timestampInMicroseconds(FramePhase.rasterFinish);
    }
    if (_lastFrameUs case final last?) _callbackLagUs = Timeline.now - last;
    if (_frames.length > _maxFrames) {
      _frames.removeRange(0, _frames.length - _maxFrames);
    }
    notifyListeners();
  }

  /// 帧开始前最近的那个事件，且没超过 [_eventWindowUs]。
  _Event? _eventFor(_Frame f) {
    _Event? hit;
    for (final e in _events) {
      if (e.at > f.start) break;
      if (f.start - e.at <= _eventWindowUs) hit = e;
    }
    return hit;
  }

  /// 报告头上的开关一行：记录期间没改过就是一种状态，改过就逐个列出。
  String _switchLine() {
    final states = {for (final f in _frames) f.switches};
    if (states.isEmpty) return '开关：${_switchState()}';
    if (states.length == 1) return '开关：${states.single}';
    return '开关：记录中改过，分段统计见下（${states.join(' / ')}）';
  }

  /// 给开发者看的纯文本报告。
  String report({String? version}) {
    final view = PlatformDispatcher.instance.implicitView;
    final display = view?.display;
    final hz = display?.refreshRate ?? 60;
    final budgetUs = (1e6 / hz).round();
    final b = StringBuffer()
      ..writeln('RUCGo 帧耗时记录${version == null ? '' : ' $version'}')
      ..writeln('屏幕 ${display?.size.width.round()}x${display?.size.height.round()} '
          'dpr ${view?.devicePixelRatio.toStringAsFixed(2)} 刷新率 ${hz.toStringAsFixed(0)}Hz '
          '每帧预算 ${(budgetUs / 1000).toStringAsFixed(1)}ms')
      ..writeln(_switchLine())
      ..writeln('时长 $seconds 秒，${_frames.length} 帧，事件 ${_events.length} 个')
      ..writeln('（时间单位 ms；超预算＝构建或栅格化任一超过每帧预算；时钟校验 ${_callbackLagUs == null ? '-' : _ms(_callbackLagUs!)}）')
      ..writeln();

    final groups = <String, List<_Frame>>{};
    for (final f in _frames) {
      final e = _eventFor(f);
      final key = e == null ? '其他（滚动、动画等）' : e.kind;
      (groups[key] ??= []).add(f);
    }
    b.writeln(_summary('全部', _frames, budgetUs));
    // 记录中途改过开关：按开关状态分开再统计一遍。
    final byState = <String, List<_Frame>>{};
    for (final f in _frames) {
      (byState[f.switches] ??= []).add(f);
    }
    if (byState.length > 1) {
      for (final MapEntry(:key, :value) in byState.entries) {
        b.writeln(_summary('[$key]', value, budgetUs));
      }
    }
    for (final MapEntry(:key, :value) in groups.entries) {
      b.writeln(_summary(key, value, budgetUs));
    }

    b
      ..writeln()
      ..writeln('最慢的 40 帧（相对开始的秒数 构建 栅格 总跨度 所在事件）');
    final worst = [..._frames]
      ..sort((x, y) => math.max(y.build, y.raster).compareTo(math.max(x.build, x.raster)));
    for (final f in worst.take(40)) {
      final e = _eventFor(f);
      b.writeln('${_sec(f.start)}s  ${_ms(f.build)}  ${_ms(f.raster)}  ${_ms(f.total)}'
          '${e == null ? '' : '  ${e.label} +${((f.start - e.at) / 1000).round()}ms'}');
    }

    b
      ..writeln()
      ..writeln('每个事件之后 ${_eventWindowUs ~/ 1000}ms 内的帧');
    for (final e in _events) {
      final fs = _frames.where((f) => f.start >= e.at && f.start - e.at <= _eventWindowUs).toList();
      if (fs.isEmpty) continue;
      final over = fs.where((f) => f.build > budgetUs || f.raster > budgetUs).length;
      final r = fs.map((f) => f.raster).toList()..sort();
      final bd = fs.map((f) => f.build).toList()..sort();
      b.writeln('${_sec(e.at)}s ${e.label}：${fs.length} 帧 超预算 $over，'
          '栅格 中位 ${_ms(_pct(r, .5))} 最大 ${_ms(r.last)}，构建 中位 ${_ms(_pct(bd, .5))} 最大 ${_ms(bd.last)}');
    }
    return b.toString();
  }

  String _summary(String name, List<_Frame> fs, int budgetUs) {
    if (fs.isEmpty) return '$name：无';
    final r = fs.map((f) => f.raster).toList()..sort();
    final bd = fs.map((f) => f.build).toList()..sort();
    final over = fs.where((f) => f.build > budgetUs || f.raster > budgetUs).length;
    String q(List<int> l) =>
        '中位 ${_ms(_pct(l, .5))} P90 ${_ms(_pct(l, .9))} P99 ${_ms(_pct(l, .99))} 最大 ${_ms(l.last)}';
    return '$name：${fs.length} 帧，超预算 $over（${(over * 100 / fs.length).toStringAsFixed(1)}%）\n'
        '  栅格 ${q(r)}\n  构建 ${q(bd)}';
  }

  String _sec(int us) => (((us - (_startedUs ?? us)) / 1e6)).toStringAsFixed(2);

  static int _pct(List<int> sorted, double p) => sorted[((sorted.length - 1) * p).round()];
  static String _ms(int us) => (us / 1000).toStringAsFixed(1);

  @visibleForTesting
  void debugAddFrame({required int start, required int build, required int raster}) =>
      _frames.add(_Frame(start: start, build: build, raster: raster, total: build + raster, switches: _switchState()));

  @visibleForTesting
  void debugAddEvent(int at, String label) => _events.add(_Event(at, label));

  @visibleForTesting
  void debugReset() {
    _frames.clear();
    _events.clear();
    _startedUs = null;
    _lastFrameUs = null;
  }
}

class _Frame {
  const _Frame({
    required this.start,
    required this.build,
    required this.raster,
    required this.total,
    required this.switches,
  });

  final int start;

  /// 这一帧到手时调试开关的状态，见 [FrameRecorder._switchState]。
  final String switches;
  final int build;
  final int raster;
  final int total;
}

class _Event {
  const _Event(this.at, this.label);

  final int at;
  final String label;

  /// 分组用的类别：标签里第一个空格前那段（推入、返回、切标签）。
  String get kind => label.split(' ').first;
}

/// 页面推入、退出时打点。页面名字取路由里第一个以 Page 结尾的控件类型，
/// 要等页面建好，所以放到下一帧取。
class _RouteMarker extends NavigatorObserver {
  _RouteMarker(this.recorder);

  final FrameRecorder recorder;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!recorder.recording || route is! PageRoute) return;
    final at = Timeline.now;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      recorder._events
        ..add(_Event(at, '推入 ${_name(route)}'))
        ..sort((a, b) => a.at.compareTo(b.at));
    });
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PageRoute) return;
    recorder.mark('返回 ${_name(route)}');
  }

  static String _name(Route<dynamic> route) {
    final named = route.settings.name;
    if (named != null) return named;
    final context = route is ModalRoute ? route.subtreeContext : null;
    String? found;
    void visit(Element e, int depth) {
      if (found != null || depth > 40) return;
      final type = e.widget.runtimeType.toString();
      if (type.endsWith('Page') && !type.startsWith('_')) {
        found = type;
        return;
      }
      e.visitChildren((c) => visit(c, depth + 1));
    }

    if (context is Element) visit(context, 0);
    return found ?? route.runtimeType.toString();
  }
}
