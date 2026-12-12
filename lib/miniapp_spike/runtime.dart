/// 迷你应用技术验证：QuickJS 算界面树，交给 Flutter 原生渲染。
///
/// 两种跑法对比：JS 跑在界面线程上（同步调用，少一次线程往返，但算久了会卡界面），
/// 或跑在常驻的后台 isolate 里（不占界面线程，多一次消息往返）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_qjs_next/flutter_qjs.dart';

/// 一次 JS 调用的结果与耗时（微秒）。
class JsResult {
  const JsResult(this.json, this.jsUs, this.roundTripUs);

  /// 界面树的 JSON 文本；空字符串表示状态没变。
  final String json;

  /// QuickJS 里执行的时间（含处理事件、渲染、转成文本、文本拷出来）。
  final int jsUs;

  /// 从发出调用到拿到结果的总时间。界面线程上跑时与 [jsUs] 几乎相同；后台跑时多出
  /// 来的就是线程往返。
  final int roundTripUs;
}

abstract interface class MiniRuntime {
  static Future<MiniRuntime> start(String sdk, String apps, {required bool background}) =>
      background ? _IsolateRuntime.spawn(sdk, apps) : Future.value(_InlineRuntime.start(sdk, apps));

  /// 起引擎、加载脚本用的时间（微秒）。
  int get startUs;

  Future<JsResult> mount(String app);
  Future<JsResult> dispatch(int version, int handler, Object? value);
  void dispose();
}

/// 引擎本体，同步执行。
class _Engine {
  _Engine._(this._js);

  final JavascriptRuntime _js;

  static (_Engine, int) start(String sdk, String apps) {
    final sw = Stopwatch()..start();
    final js = QuickJsRuntime2();
    final engine = _Engine._(js);
    engine._eval(sdk);
    engine._eval(apps);
    return (engine, sw.elapsedMicroseconds);
  }

  String _eval(String code) {
    final r = _js.evaluate(code);
    if (r.isError) throw StateError('JS 出错：${r.stringResult}');
    return r.stringResult;
  }

  (String, int) mount(String app) {
    final sw = Stopwatch()..start();
    final json = _eval('__mount(${jsonEncode(app)})');
    return (json, sw.elapsedMicroseconds);
  }

  (String, int) dispatch(int version, int handler, Object? value) {
    final sw = Stopwatch()..start();
    final arg = value == null ? '' : ', ${jsonEncode(jsonEncode(value))}';
    final json = _eval('__dispatch($version, $handler$arg)');
    return (json, sw.elapsedMicroseconds);
  }

  void dispose() => _js.dispose();
}

class _InlineRuntime implements MiniRuntime {
  _InlineRuntime(this._engine, this.startUs);

  factory _InlineRuntime.start(String sdk, String apps) {
    final (engine, us) = _Engine.start(sdk, apps);
    return _InlineRuntime(engine, us);
  }

  final _Engine _engine;
  @override
  final int startUs;

  JsResult _wrap((String, int) r) => JsResult(r.$1, r.$2, r.$2);

  @override
  Future<JsResult> mount(String app) => Future.value(_wrap(_engine.mount(app)));

  @override
  Future<JsResult> dispatch(int version, int handler, Object? value) =>
      Future.value(_wrap(_engine.dispatch(version, handler, value)));

  @override
  void dispose() => _engine.dispose();
}

void _work((SendPort, String, String) args) {
  final (reply, sdk, apps) = args;
  final (engine, us) = _Engine.start(sdk, apps);
  final inbox = ReceivePort();
  reply.send((inbox.sendPort, us));
  inbox.listen((message) {
    switch (message) {
      case (final int id, 'mount', final String app, _, _):
        reply.send((id, engine.mount(app)));
      case (final int id, 'dispatch', _, final int version, (final int handler, final Object? value)):
        reply.send((id, engine.dispatch(version, handler, value)));
      case null:
        engine.dispose();
        inbox.close();
    }
  });
}

class _IsolateRuntime implements MiniRuntime {
  _IsolateRuntime._(this._inbox);

  final ReceivePort _inbox;
  late final SendPort _worker;
  @override
  late final int startUs;
  final _waiting = <int, (Completer<JsResult>, Stopwatch)>{};
  var _next = 0;

  static Future<MiniRuntime> spawn(String sdk, String apps) async {
    final sw = Stopwatch()..start();
    final rt = _IsolateRuntime._(ReceivePort());
    final ready = Completer<void>();
    rt._inbox.listen((message) {
      switch (message) {
        case (final SendPort worker, final int _):
          rt._worker = worker;
          ready.complete();
        case (final int id, (final String json, final int jsUs)):
          final (completer, watch) = rt._waiting.remove(id)!;
          completer.complete(JsResult(json, jsUs, watch.elapsedMicroseconds));
      }
    });
    await Isolate.spawn(_work, (rt._inbox.sendPort, sdk, apps), debugName: 'miniapp-spike');
    await ready.future;
    // 后台起引擎的总时间（含起 isolate），比界面线程上跑的多出 isolate 启动。
    rt.startUs = sw.elapsedMicroseconds;
    return rt;
  }

  Future<JsResult> _send(String kind, String app, int version, (int, Object?)? event) {
    final id = _next++;
    final completer = Completer<JsResult>();
    _waiting[id] = (completer, Stopwatch()..start());
    _worker.send((id, kind, app, version, event));
    return completer.future;
  }

  @override
  Future<JsResult> mount(String app) => _send('mount', app, 0, null);

  @override
  Future<JsResult> dispatch(int version, int handler, Object? value) =>
      _send('dispatch', '', version, (handler, value));

  @override
  void dispose() {
    _worker.send(null);
    _inbox.close();
  }
}
