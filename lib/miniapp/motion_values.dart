/// 迷你应用里会动的数（miniapps/sdk/motion.ts）在界面线程这边的样子。
///
/// 应用把会动的数写进界面树的参数里，树里是这几种：
/// - `{$m: 编号, v: 初值}`：motion() 建的。让它动的话经 `ui.motion` 送来（见 [MiniMotions.run]），
///   手势、滚动直接写它（[MiniMotions.put]），都不经过 JS。
/// - `{$x: 来源, in, out}`：按区间换算，可以换算成颜色。
/// - `{$clock: 0}` 走过的秒数；`{$clock: n}` 每 n 秒从 0 到 1。
/// - `{$f: 函数源码, a: 参数, v: 初值}`：应用自己写的每帧函数，在界面线程的 [MiniFrames] 里跑。
///
/// 每一帧只算在屏幕上、来源变了的那些，算完让用它们的组件重画；没有东西在动就不要帧。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_qjs_next/flutter_qjs.dart';

import '../design/motion.dart';

/// 两个色调之间：深浅色切换时由画的那边取颜色。
class ToneMix {
  const ToneMix(this.a, this.b, this.t);

  final String a;
  final String b;
  final double t;

  /// 只认色调名的地方取近的那个。
  String get nearest => t < 0.5 ? a : b;
}

// ---------------------------------------------------------------- 参数里的写法

/// 参数里一个会动的数。普通的值不是它（[parse] 交回 null）。
sealed class MotionExpr {
  static bool isMotion(Object? p) => p is Map && (p.containsKey(r'$m') || p.containsKey(r'$x') || p.containsKey(r'$clock') || p.containsKey(r'$f'));

  static MotionExpr? parse(Object? p, MiniMotions motions) => switch (p) {
    {r'$m': final String id} => _CellExpr(motions._cell(id, p['v'])),
    {r'$clock': final num period} => _ClockExpr(period.toDouble()),
    {r'$x': final Object of, 'in': final List<Object?> from, 'out': final List<Object?> to}
        when from.length >= 2 && from.length == to.length =>
      switch (parse(of, motions)) {
        final source? => _MapExpr(source, [for (final x in from) _number(x)], to, p['extend'] == true),
        null => null,
      },
    {r'$f': final String source, 'a': final Map<Object?, Object?> args} => _FrameExpr(source, {
      for (final MapEntry(:key, :value) in args.entries) '$key': parse(value, motions) ?? value,
    }, p['v']),
    _ => null,
  };

  /// 跟着哪些数变。
  void _sources(Set<MotionCell> into);
  bool get _clocked;

  /// 里面的每帧函数，里层在前。
  void _frames(List<_FrameExpr> into) {}

  /// 此刻的值。每帧函数的结果已由 [MiniFrames] 算好。
  Object? _value(MiniMotions m);
}

double _number(Object? x) => x is num && x.isFinite ? x.toDouble() : 0;

class _CellExpr extends MotionExpr {
  _CellExpr(this.cell);

  final MotionCell cell;

  @override
  void _sources(Set<MotionCell> into) => into.add(cell);
  @override
  bool get _clocked => false;
  @override
  Object? _value(MiniMotions m) => cell.value;
}

class _ClockExpr extends MotionExpr {
  _ClockExpr(this.period);

  final double period;

  @override
  void _sources(Set<MotionCell> into) {}
  @override
  bool get _clocked => true;
  @override
  Object? _value(MiniMotions m) => period > 0 ? (m._seconds / period) % 1 : m._seconds;
}

class _MapExpr extends MotionExpr {
  _MapExpr(this.source, this.from, this.to, this.extend);

  final MotionExpr source;
  final List<double> from;
  final List<Object?> to;
  final bool extend;

  @override
  void _sources(Set<MotionCell> into) => source._sources(into);
  @override
  bool get _clocked => source._clocked;
  @override
  void _frames(List<_FrameExpr> into) => source._frames(into);

  @override
  Object? _value(MiniMotions m) {
    final at = _number(source._value(m));
    var i = 1;
    while (i < from.length - 1 && at > from[i]) {
      i++;
    }
    final span = from[i] - from[i - 1];
    var t = span == 0 ? 1.0 : (at - from[i - 1]) / span;
    if (!extend) t = t.clamp(0, 1);
    return switch ((to[i - 1], to[i])) {
      (final num a, final num b) => a + (b - a) * t,
      (final String a, final String b) => ToneMix(a, b, t.clamp(0, 1)),
      _ => 0.0,
    };
  }
}

class _FrameExpr extends MotionExpr {
  _FrameExpr(this.source, this.args, this.last);

  final String source;
  final Map<String, Object?> args;

  /// 最近一次的结果。函数出错、超时后停在这里。
  Object? last;

  @override
  void _sources(Set<MotionCell> into) {
    for (final a in args.values) {
      if (a is MotionExpr) a._sources(into);
    }
  }

  @override
  bool get _clocked => args.values.any((a) => a is MotionExpr && a._clocked);

  @override
  void _frames(List<_FrameExpr> into) {
    for (final a in args.values) {
      if (a is MotionExpr) a._frames(into);
    }
    into.add(this);
  }

  /// 参数里还有没有别的每帧函数：有的要等它们先算好。
  late final int depth = [for (final a in args.values) if (a is MotionExpr) _depthOf(a)].fold(0, math.max);

  static int _depthOf(MotionExpr e) {
    final inner = <_FrameExpr>[];
    e._frames(inner);
    return inner.fold(0, (d, f) => math.max(d, f.depth + 1));
  }

  Map<String, Object?> _input(MiniMotions m) => {
    for (final MapEntry(:key, :value) in args.entries)
      key: switch (value) {
        final MotionExpr e => switch (e._value(m)) {
          final ToneMix t => t.nearest,
          final v => v,
        },
        _ => value,
      },
  };

  @override
  Object? _value(MiniMotions m) => last;
}

// ---------------------------------------------------------------- 会动的数

/// 一个会动的数。
class MotionCell {
  MotionCell(this.value);

  double value;
  double velocity = 0;
  Simulation? _sim;

  /// 这段动画从哪一帧开始；还没走第一帧时为空。
  Duration? _started;
  bool _endless = false;
  void Function(bool finished)? _done;

  bool get moving => _sim != null;
}

/// 用会动的数的一处：来源变了，[update] 被叫来重画。
class MotionClient {
  MotionClient(this.exprs, this.update) {
    for (final e in exprs) {
      e._sources(_cells);
      e._frames(_frames);
      _clocked |= e._clocked;
    }
  }

  final List<MotionExpr> exprs;
  final void Function() update;
  final _cells = <MotionCell>{};
  final _frames = <_FrameExpr>[];
  bool _clocked = false;
}

/// 一个应用的全部会动的数，由一个 [Ticker] 带着走。
class MiniMotions {
  MiniMotions({this.onLog, this.still = false});

  /// 应用写错时的说明（每帧函数出错、超时）。
  final void Function(String level, String message)? onLog;

  /// 不动：截图用。数直接到位，时间停在 0。
  final bool still;

  /// 系统开了「减少动态效果」：同样直接到位、不走时间。用它的组件画的时候告诉这里。
  bool reduced = false;

  bool get _jump => still || reduced;

  final _cells = <String, MotionCell>{};
  final _clients = <MotionClient>{};
  final _moving = <MotionCell>{};
  final _changed = <MotionCell>{};
  Ticker? _ticker;
  Duration? _last;
  double _seconds = 0;
  int _screens = 0;
  bool _disposed = false;

  MotionCell _cell(String id, Object? initial) => _cells[id] ??= MotionCell(_number(initial));

  /// 参数里 `{$m}` 指的那个数，别的写法交回 null。
  MotionCell? cellOf(Object? p) => switch (p) {
    {r'$m': final String id} => _cell(id, p['v']),
    _ => null,
  };

  /// 应用的界面开着几处。一处都没有时没有帧可走，动画直接到终点。
  void attach() => _screens++;
  void detach() => _screens--;

  /// 应用叫一个数动：`{id, v, to | set, …Move}`，都没给就是问此刻的值。
  Future<Object?> run(Map<String, Object?> a) {
    final cell = _cell(a['id']! as String, a['v']);
    if (a['set'] case final num v) {
      put(cell, v.toDouble());
      return Future.value();
    }
    final stops = switch (a['to']) {
      final num v => [v.toDouble()],
      final List<Object?> list when list.isNotEmpty => [for (final v in list) _number(v)],
      _ => null,
    };
    if (stops == null) return Future.value(cell.value);
    if (_screens <= 0) {
      put(cell, stops.last);
      return Future.value(true);
    }
    final c = _Finish();
    drive(cell, stops, a, c.call);
    // 一直重复的没有「到了」。
    return cell._endless ? Future.value(true) : c.future;
  }

  /// 动到 [stops]（依次经过），[move] 是 SDK 的 Move。
  void drive(MotionCell cell, List<double> stops, [Map<Object?, Object?> move = const {}, void Function(bool finished)? done]) {
    stop(cell);
    final repeat = move['repeat'];
    if (_jump) {
      // 重复的动画不动，留在原处。
      if (repeat == null) _set(cell, stops.last);
      done?.call(true);
      return;
    }
    final times = switch (repeat) {
      true => null,
      final num n => 1 + n.clamp(0, 1000).toInt(),
      _ => 1,
    };
    final duration = move['duration'];
    final Simulation sim;
    if (duration is num || stops.length > 1 || times != 1) {
      final ms = duration is num ? duration.toDouble().clamp(1.0, 600000.0) : 240.0 * stops.length;
      sim = _Stops([cell.value, ...stops], ms / 1000, _curve(move['curve']), times);
    } else {
      sim = SpringSimulation(_spring(move['spring']), cell.value, stops.last, cell.velocity, snapToEnd: true)
        ..tolerance = Tolerance(distance: _near(cell.value, stops.last), velocity: _near(cell.value, stops.last) * 10);
    }
    final delay = move['delay'];
    animate(cell, delay is num && delay > 0 ? _Delayed(sim, delay / 1000, cell.value) : sim, done);
    cell._endless = times == null;
  }

  /// 透明度这类小的数要走得更细才算到。
  static double _near(double a, double b) => math.max(1e-4, math.min(0.1, (a - b).abs() / 1000));

  void animate(MotionCell cell, Simulation sim, [void Function(bool finished)? done]) {
    stop(cell);
    cell
      .._sim = sim
      .._started = null
      .._endless = false
      .._done = done;
    _moving.add(cell);
    _wake();
  }

  /// 停在此刻的位置。
  void stop(MotionCell cell) {
    if (cell._sim == null) return;
    cell._sim = null;
    _moving.remove(cell);
    final done = cell._done;
    cell._done = null;
    done?.call(false);
  }

  /// 直接换成 [v]：手指、滚动、应用的 set。
  void put(MotionCell cell, double v, {double velocity = 0}) {
    stop(cell);
    cell.velocity = velocity;
    _set(cell, v);
  }

  void _set(MotionCell cell, double v) {
    if (cell.value == v) return;
    cell.value = v;
    _changed.add(cell);
    // 滚动是在这一帧的动画阶段里报的：当场算完，和滚动画在同一帧。
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.transientCallbacks && !_ticking) {
      _refresh();
    } else {
      _wake();
    }
  }

  // ---- 用的人 ----

  void add(MotionClient c) {
    _clients.add(c);
    _compute([c]);
    if (c._clocked || _moving.isNotEmpty) _wake();
  }

  void remove(MotionClient c) => _clients.remove(c);

  /// 跟着 [cell] 这一个数。
  MotionExpr follow(MotionCell cell) => _CellExpr(cell);

  /// [e] 此刻的值。
  Object? valueOf(MotionExpr e) => e._value(this);

  // ---- 每一帧 ----

  bool _ticking = false;

  bool get _busy {
    if (_changed.isNotEmpty) return true;
    if (_moving.any((c) => !c._endless)) return true;
    if (_moving.isEmpty && !_clients.any((c) => c._clocked)) return false;
    return _clients.any((c) => (c._clocked && !_jump) || c._cells.any(_moving.contains));
  }

  void _wake() {
    if (_disposed || !_busy) return;
    final ticker = _ticker ??= Ticker(_tick, debugLabel: 'miniapp motion');
    if (ticker.isActive) return;
    _last = null;
    ticker.start();
  }

  void _tick(Duration _) {
    _ticking = true;
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    if (_last case final last?) {
      // 切走再回来不跳一大截。
      if (!_jump) _seconds += math.min((now - last).inMicroseconds / 1e6, 0.1);
    }
    _last = now;
    final finished = <MotionCell>[];
    for (final cell in _moving) {
      final sim = cell._sim!;
      final t = (now - (cell._started ??= now)).inMicroseconds / 1e6;
      final over = sim.isDone(t);
      cell
        ..value = sim.x(t)
        ..velocity = over ? 0 : sim.dx(t);
      if (!cell.value.isFinite) cell.value = 0;
      _changed.add(cell);
      if (over) finished.add(cell);
    }
    _refresh();
    for (final cell in finished) {
      cell._sim = null;
      _moving.remove(cell);
      final done = cell._done;
      cell._done = null;
      done?.call(true);
    }
    _ticking = false;
    if (!_busy) {
      _ticker?.stop();
      _last = null;
    }
  }

  void _refresh() {
    final due = [
      for (final c in _clients)
        if ((c._clocked && !_jump) || c._cells.any(_changed.contains)) c,
    ];
    _changed.clear();
    if (due.isEmpty) return;
    _compute(due);
    for (final c in due) {
      if (_clients.contains(c)) c.update();
    }
  }

  /// 算这些地方的每帧函数。参数里又用到每帧函数的，按层先后算。
  void _compute(List<MotionClient> clients) {
    var frames = [for (final c in clients) ...c._frames];
    for (var depth = 0; frames.isNotEmpty; depth++) {
      final now = [for (final f in frames) if (f.depth == depth) f];
      frames = [for (final f in frames) if (f.depth > depth) f];
      if (now.isEmpty) continue;
      final out = MiniFrames.shared.run([for (final f in now) (f.source, f._input(this))], onLog);
      for (final (i, f) in now.indexed) {
        if (out[i] case final v?) f.last = v;
      }
    }
  }

  void dispose() {
    _disposed = true;
    _ticker?.dispose();
    _ticker = null;
    for (final c in [..._moving]) {
      stop(c);
    }
    _clients.clear();
  }

  static Curve _curve(Object? name) => switch (name) {
    'exit' => Motion.exitCurve,
    'inOut' => Curves.easeInOut,
    'linear' => Curves.linear,
    _ => Motion.enterCurve,
  };

  static SpringDescription _spring(Object? name) => switch (name) {
    'gentle' => _gentle,
    'bouncy' => _bouncy,
    _ => Motion.spring,
  };
  static final _gentle = SpringDescription.withDampingRatio(mass: 1, stiffness: 120, ratio: 1);
  static final _bouncy = SpringDescription.withDampingRatio(mass: 1, stiffness: 320, ratio: 0.55);
}

/// `x.to()` 的结果：到了为真，中途被接管为假。
class _Finish {
  final _c = Completer<bool>();
  Future<bool> get future => _c.future;
  void call(bool finished) {
    if (!_c.isCompleted) _c.complete(finished);
  }
}

/// 依次经过几个数，每段一样长、各走一遍曲线。[times] 为空时一直重复。
class _Stops extends Simulation {
  _Stops(this.stops, this.seconds, this.curve, this.times);

  final List<double> stops;
  final double seconds;
  final Curve curve;
  final int? times;

  /// 第二遍起从第一个目标开始：起点只是当时在哪。只有一个目标时每遍都从起点走。
  @override
  double x(double time) {
    final n = times;
    if (n != null && time >= seconds * n) return stops.last;
    final round = time ~/ seconds;
    final list = round > 0 && stops.length > 2 ? stops.sublist(1) : stops;
    final at = (time % seconds) / seconds * (list.length - 1);
    final i = at.floor().clamp(0, list.length - 2);
    return list[i] + (list[i + 1] - list[i]) * curve.transform((at - i).clamp(0, 1));
  }

  @override
  double dx(double time) => (x(time + 0.001) - x(math.max(0, time - 0.001))) / 0.002;

  @override
  bool isDone(double time) => times != null && time >= seconds * times!;
}

class _Delayed extends Simulation {
  _Delayed(this.inner, this.delay, this.from);

  final Simulation inner;
  final double delay;
  final double from;

  @override
  double x(double time) => time < delay ? from : inner.x(time - delay);
  @override
  double dx(double time) => time < delay ? 0 : inner.dx(time - delay);
  @override
  bool isDone(double time) => time >= delay && inner.isDone(time - delay);
}

// ---------------------------------------------------------------- 每帧函数

/// 应用写的每帧函数在这里跑：界面线程里一份单独的 QuickJS，各应用共用，里面除了语言自带的什么都没有，
/// 函数之间也碰不到（全局对象是冻住的）。一帧里要算的一次调用全算完，最多 [limit]；超时的那个函数从此
/// 不再跑，停在最后一次的值。
class MiniFrames {
  static final shared = MiniFrames();

  static const limit = Duration(milliseconds: 4);

  QuickJsRuntime2? _js;
  final _ids = <String, int>{};

  /// 出过错的函数：不再跑。
  final _bad = <String>{};
  var _calls = 0;

  /// 用过的函数太多（应用把变着的数拼进源码）就换一份引擎。
  static const _capacity = 400;

  static const _prelude = r'''
var __fns = [], __at = -1;
function __add(fn) { __fns.push(fn); }
function __run(call, handle, kind, list) {
  var out = [];
  for (var i = 0; i < list.length; i++) {
    __at = list[i][0];
    try {
      var v = __fns[__at](list[i][1]);
      out.push(typeof v === 'number' ? (v === v && v - v === 0 ? v : 0) : typeof v === 'string' ? v : { e: '要交回数字或文字' });
    } catch (e) { out.push({ e: String(e && e.message || e) }); }
  }
  __at = -1;
  return [out];
}
function __next() {}
function __where() { return __at; }
[Object, Array, String, Number, Boolean, Function, RegExp, Date, Map, Set, Promise].forEach(function (c) { Object.freeze(c); Object.freeze(c.prototype); });
Object.freeze(Math); Object.freeze(JSON);
''';

  QuickJsRuntime2 _engine() {
    if (_js case final js? when _ids.length < _capacity) return js;
    _js?.dispose();
    _ids.clear();
    final js = _js = QuickJsRuntime2(autoExecutePendingJobs: false, memoryLimit: 8 << 20);
    js.evaluate(_prelude);
    js.bridge.bind();
    return js;
  }

  /// 算一批。算不出来的交回 null（调用方留着上一次的值）。
  List<Object?> run(List<(String, Map<String, Object?>)> batch, void Function(String level, String message)? onLog) {
    final out = List<Object?>.filled(batch.length, null);
    void fail(String source, String why) {
      if (_bad.add(source)) onLog?.call('error', 'frame 的函数停了：$why\n$source');
    }

    final js = _engine();
    var fresh = false;
    for (final (source, _) in batch) {
      if (_ids.containsKey(source) || _bad.contains(source)) continue;
      final r = js.evaluate('__add((function (__memo, __lazy) { "use strict"; return ($source\n); })(function (a, b, f) { return f; }))');
      if (r.isError) {
        fail(source, r.stringResult);
      } else {
        _ids[source] = _ids.length;
        fresh = true;
      }
    }
    final at = [for (final (i, (source, _)) in batch.indexed) if (!_bad.contains(source)) i];
    if (at.isEmpty) return out;
    // 头一次跑还要编译，放宽一些。
    js.setTimeout(fresh ? 40 : limit.inMilliseconds);
    try {
      final r = js.bridge.call(_calls++, 0, 0, [for (final i in at) [_ids[batch[i].$1], batch[i].$2]]);
      final values = r.value! as List<Object?>;
      for (final (k, i) in at.indexed) {
        switch (values[k]) {
          case {'e': final String why}:
            fail(batch[i].$1, why);
          case final v:
            out[i] = v;
        }
      }
    } on JsBridgeException {
      js.setTimeout(0);
      final slow = int.tryParse(js.evaluate('__where()').stringResult) ?? -1;
      final source = _ids.entries.where((e) => e.value == slow).firstOrNull?.key;
      if (source != null) fail(source, '一帧里算得太久（所有的加起来最多 ${limit.inMilliseconds} 毫秒）');
    } finally {
      js.setTimeout(0);
    }
    return out;
  }
}
