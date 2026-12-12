/// 用 JS（TSX 编译后）写的插件（技术验证）。
///
/// 每个 JS 插件一个后台 isolate、一份 QuickJS。插件顶层代码调 `intercept(name, fn)`、
/// `on(name, fn)` 登记，Dart 这边按名字找到服务方法，在内核里登记一个代理：调用来了
/// 就把参数编成 JSON 交给 isolate，JS 里的 `next(args)` 再回到主 isolate 往里走，结果
/// 送回 JS，JS 交回最终结果。跨 isolate 的每一趟都带编号，几次调用可以交错。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_qjs_next/flutter_qjs.dart';

import 'kernel.dart';

/// 一个服务方法在 JS 那边长什么样：参数、结果怎么编成 JSON，JS 改过的结果怎么解回来。
class JsCodec<A, R> {
  const JsCodec({
    required this.method,
    required this.encodeArgs,
    required this.decodeArgs,
    required this.encodeResult,
    required this.decodeResult,
  });

  final Method<A, R> method;
  final Object? Function(A args) encodeArgs;
  final A Function(Object? json, A original) decodeArgs;
  final Object? Function(R result) encodeResult;

  /// [inner] 是里面一层真正给出的结果：JS 只能改编进 JSON 的部分，其余（如工具对象）
  /// 照它拼回去。
  final R Function(Object? json, R inner) decodeResult;

  void register(
    PluginScope scope,
    Future<Object?> Function(int handle, Object? args, Future<Object?> Function(Object? args) next) invoke,
    int handle,
  ) {
    scope.intercept<A, R>(method, (args, next) async {
      R? innerResult;
      final out = await invoke(handle, encodeArgs(args), (json) async {
        final r = await next(decodeArgs(json, args));
        innerResult = r;
        return encodeResult(r);
      });
      final inner = innerResult;
      if (inner == null) throw StateError('JS 插件没有往里走就给了结果');
      return decodeResult(out, inner);
    });
  }
}

/// JS 里的 SDK：登记、调用、next、把要发给 Dart 的消息攒在 outbox。
const _prelude = r'''
var __handles = [], __regs = [], __outbox = [], __pending = {};
function intercept(name, fn) { __handles.push(fn); __regs.push({ kind: 'intercept', name: name, handle: __handles.length - 1 }); }
function on(name, fn) { __handles.push(fn); __regs.push({ kind: 'on', name: name, handle: __handles.length - 1 }); }
function __registrations() { return JSON.stringify(__regs); }
function __drain() { var o = __outbox; __outbox = []; return JSON.stringify(o); }
function __invoke(call, handle, argsJson) {
  var args = JSON.parse(argsJson);
  var next = function (a) {
    return new Promise(function (resolve, reject) {
      __pending[call] = { resolve: resolve, reject: reject };
      __outbox.push({ t: 'next', call: call, args: a === undefined ? args : a });
    });
  };
  Promise.resolve().then(function () { return __handles[handle](args, next); }).then(
    function (v) { __outbox.push({ t: 'done', call: call, ok: true, value: v === undefined ? null : v }); },
    function (e) { __outbox.push({ t: 'done', call: call, ok: false, value: String(e && e.stack || e) }); });
}
function __next(call, ok, json) {
  var p = __pending[call]; delete __pending[call];
  if (ok) p.resolve(JSON.parse(json)); else p.reject(new Error(json));
}
''';

class JsPlugin extends Plugin {
  JsPlugin({required this.id, required this.code, required this.codecs, this.trust = Trust.user});

  @override
  final String id;
  @override
  final Trust trust;
  final String code;

  /// 这个插件能碰到的服务方法，按名字。
  final Map<String, JsCodec<dynamic, dynamic>> codecs;

  Isolate? _isolate;
  SendPort? _worker;
  final _inbox = ReceivePort();
  final _calls = <int, _Call>{};
  var _nextCall = 0;

  /// 起引擎到登记完花了多久（微秒）。
  int? startupMicros;

  @override
  Future<void> setup(PluginScope scope) async {
    final sw = Stopwatch()..start();
    final ready = Completer<List<dynamic>>();
    _inbox.listen((message) {
      switch (message) {
        case final SendPort port:
          _worker = port;
        case ('ready', final String regs):
          ready.complete(jsonDecode(regs) as List<dynamic>);
        case ('fatal', final String error):
          if (!ready.isCompleted) ready.completeError(StateError(error));
          for (final c in _calls.values) {
            c.done.completeError(StateError(error));
          }
          _calls.clear();
        case ('out', final String json):
          _handle(jsonDecode(json) as List<dynamic>);
      }
    });
    _isolate = await Isolate.spawn(_work, (_inbox.sendPort, code));
    final regs = await ready.future;
    for (final r in regs.cast<Map<String, dynamic>>()) {
      final name = r['name'] as String;
      final handle = r['handle'] as int;
      switch (r['kind']) {
        case 'intercept':
          final codec = codecs[name] ?? (throw PolicyError('$id 想包的 $name 不存在或不对插件开放'));
          codec.register(scope, _invoke, handle);
      }
    }
    startupMicros = sw.elapsedMicroseconds;
  }

  Future<Object?> _invoke(int handle, Object? args, Future<Object?> Function(Object? args) next) {
    final id = _nextCall++;
    final call = _Call(next);
    _calls[id] = call;
    _worker!.send(('invoke', id, handle, jsonEncode(args)));
    return call.done.future;
  }

  void _handle(List<dynamic> messages) {
    for (final m in messages.cast<Map<String, dynamic>>()) {
      final id = m['call'] as int;
      final call = _calls[id];
      if (call == null) continue;
      switch (m['t']) {
        case 'next':
          call
              .next(m['args'])
              .then(
                (v) => _worker?.send(('next', id, true, jsonEncode(v))),
                onError: (Object e) => _worker?.send(('next', id, false, '$e')),
              );
        case 'done':
          _calls.remove(id);
          if (m['ok'] == true) {
            call.done.complete(m['value']);
          } else {
            call.done.completeError(StateError('${m['value']}'));
          }
      }
    }
  }

  @override
  void dispose() {
    _worker?.send(null);
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _inbox.close();
  }
}

class _Call {
  _Call(this.next);

  final Future<Object?> Function(Object? args) next;
  final done = Completer<Object?>();
}

void _work((SendPort, String) args) {
  final (reply, code) = args;
  final js = QuickJsRuntime2(autoExecutePendingJobs: false, timeout: 5000);
  for (final (src, name) in [(_prelude, 'sdk.js'), (code, 'plugin.js')]) {
    final r = js.evaluate(src, name: name);
    if (r.isError) {
      reply.send(('fatal', '$name：${r.stringResult}'));
      js.dispose();
      return;
    }
  }
  js.executePendingJobs();

  void flush() {
    js.executePendingJobs();
    final r = js.evaluate('__drain()');
    if (r.isError) {
      reply.send(('fatal', r.stringResult));
      return;
    }
    if (r.stringResult != '[]') reply.send(('out', r.stringResult));
  }

  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  reply.send(('ready', js.evaluate('__registrations()').stringResult));
  inbox.listen((message) {
    switch (message) {
      case ('invoke', final int id, final int handle, final String json):
        js.evaluate('__invoke($id, $handle, ${jsonEncode(json)})');
        flush();
      case ('next', final int id, final bool ok, final String json):
        js.evaluate('__next($id, $ok, ${jsonEncode(json)})');
        flush();
      case null:
        inbox.close();
        js.dispose();
    }
  });
}
