/// 迷你应用的引擎：QuickJS 跑在常驻的后台 isolate 里，界面线程只收补丁、办能力调用。
///
/// 放后台是技术验证定下的（2026-12-11 真机）：点按比放界面线程只慢约 3 ms，滚动时挪
/// 列表窗口不占界面线程，应用写出死循环也卡不住 App——卡住的只是它自己的 isolate，
/// 关掉重开即可。
///
/// 一步（挂载、一个事件、一个能力调用办完）在 JS 里跑完后交回一份结果：界面补丁、
/// 新发起的能力调用、日志。能力在界面线程这边办（插件与应用状态都在这边），办完
/// 把结果送回后台。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_js/flutter_js.dart';

import 'tree.dart';

/// 能力调用失败。[code] 照能力层草案的错误码，如 `denied`、`unavailable`。
class CapabilityError implements Exception {
  const CapabilityError(this.code, this.message);

  final String code;
  final String message;

  Map<String, Object?> toJson() => {'code': code, 'message': message};

  @override
  String toString() => '$code: $message';
}

/// 办一个能力调用。不认识的名字抛 `CapabilityError('unknown', …)`。
typedef CapabilityHandler = Future<Object?> Function(String name, Object? args);

typedef MiniLog = void Function(String level, String message);

/// 一步的耗时，给调试用。
class MiniStepTiming {
  const MiniStepTiming(this.jsUs, this.patchNodes);

  final int jsUs;
  final int patchNodes;
}

/// 界面线程这一侧。
class MiniAppHost extends ChangeNotifier {
  MiniAppHost._(this._capabilities, this._onLog);

  final CapabilityHandler _capabilities;
  final MiniLog? _onLog;
  final _tree = MiniTree();
  final _inbox = ReceivePort();
  final _errors = ReceivePort();
  SendPort? _worker;
  Isolate? _isolate;
  bool _disposed = false;

  /// 当前的界面树。挂载完成前是 null。
  MiniNode? get root => _tree.root;

  /// 应用出了不能继续的错（渲染抛异常、isolate 崩了）。
  String? get error => _error;
  String? _error;

  /// 最近一步的耗时。
  MiniStepTiming? get lastStep => _lastStep;
  MiniStepTiming? _lastStep;

  /// 起引擎、加载运行时与应用、挂载。应用代码有语法错误时 [error] 有值，不抛出。
  static Future<MiniAppHost> start({
    required String runtime,
    required String bundle,
    required CapabilityHandler capabilities,
    MiniLog? onLog,
  }) async {
    final host = MiniAppHost._(capabilities, onLog);
    final ready = Completer<void>();
    host._inbox.listen((message) {
      if (host._disposed) return;
      switch (message) {
        case final SendPort worker:
          host._worker = worker;
          ready.complete();
        case ('step', final String json, final int jsUs):
          host._onStep(json, jsUs);
        case ('fatal', final String text):
          host._fail(text);
          if (!ready.isCompleted) ready.complete();
      }
    });
    host._errors.listen((message) {
      final [error, _] = message as List;
      host._fail('$error');
      if (!ready.isCompleted) ready.complete();
    });
    host._isolate = await Isolate.spawn(_work, (host._inbox.sendPort, runtime, bundle),
        debugName: 'miniapp', onError: host._errors.sendPort);
    await ready.future;
    host._worker?.send(('mount',));
    return host;
  }

  /// 用户操作或列表要行。
  void event(int handler, [Object? value]) {
    if (_error != null) return;
    _worker?.send(('event', handler, value == null ? null : jsonEncode(value)));
  }

  void _onStep(String json, int jsUs) {
    final result = jsonDecode(json) as Map<String, Object?>;
    for (final log in (result['logs'] as List<Object?>? ?? const [])) {
      final [level, text] = log! as List<Object?>;
      _onLog?.call(level! as String, text! as String);
    }
    var nodes = 0;
    if (result['patch'] case final Map<String, Object?> patch) {
      nodes = _tree.apply(patch);
    }
    _lastStep = MiniStepTiming(jsUs, nodes);
    if (result['error'] case final String error) {
      _fail(error);
      return;
    }
    for (final c in (result['calls'] as List<Object?>? ?? const [])) {
      final [id, name, args] = c! as List<Object?>;
      _run(id! as int, name! as String, args);
    }
    if (nodes > 0) notifyListeners();
  }

  Future<void> _run(int id, String name, Object? args) async {
    Object? result;
    var ok = true;
    try {
      result = await _capabilities(name, args);
    } on CapabilityError catch (e) {
      ok = false;
      result = e.toJson();
    } catch (e) {
      ok = false;
      result = CapabilityError('failed', '$e').toJson();
    }
    if (_disposed) return;
    _worker?.send(('resolve', id, ok, jsonEncode(result)));
  }

  void _fail(String text) {
    _error = text;
    _onLog?.call('error', text);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _worker?.send(null);
    _inbox.close();
    _errors.close();
    // 应用卡在死循环里时，上面那条消息永远收不到。
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    super.dispose();
  }
}

/// 后台 isolate。
void _work((SendPort, String, String) args) {
  final (reply, runtime, bundle) = args;
  final js = QuickJsRuntime2();
  String? load(String code, String name) {
    final r = js.evaluate(code, name: name);
    return r.isError ? '$name 加载失败：${r.stringResult}' : null;
  }

  final problem = load(runtime, 'runtime.js') ?? load(bundle, 'app.js');
  if (problem != null) {
    reply.send(('fatal', problem));
    js.dispose();
    return;
  }

  void step(String code) {
    final sw = Stopwatch()..start();
    final r = js.evaluate(code);
    if (r.isError) {
      reply.send(('fatal', r.stringResult));
      return;
    }
    reply.send(('step', r.stringResult, sw.elapsedMicroseconds));
  }

  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  inbox.listen((message) {
    switch (message) {
      case ('mount',):
        step('__mount()');
      case ('event', final int id, final String? value):
        step(value == null ? '__event($id)' : '__event($id, ${jsonEncode(value)})');
      case ('resolve', final int id, final bool ok, final String json):
        final r = js.evaluate('__resolve($id, $ok, ${jsonEncode(json)})');
        if (r.isError) {
          reply.send(('fatal', r.stringResult));
          return;
        }
        js.executePendingJob();
        step('__settle()');
      case null:
        inbox.close();
        js.dispose();
    }
  });
}
