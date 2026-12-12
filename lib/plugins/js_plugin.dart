/// 用 JS（TSX 编译后）写的插件（技术验证）。
///
/// 所有 JS 插件共用一个后台 isolate（[JsHost]），每个插件在里面一份自己的 QuickJS。
/// 插件顶层代码调 `intercept` / `after` / `before` / `on` 登记；Dart 这边按名字找到服务
/// 方法，把这一层交给 [JsHost] 统一执行（[LayerGroup]）。
///
/// 省开销的几处：
/// - 内核把连着的几层 JS 插件一次交给宿主，在后台 isolate 里串成一条链，跨 isolate 只走一趟。
/// - 只改结果（`after`）的几层：主 isolate 先往里走完，再一趟把结果送去改；只改参数
///   （`before`）的几层：一趟改完参数，主 isolate 再往里走。都只一个来回。
/// - 长字符串（≥200 字）第一次送给某个插件时带原文和编号，之后只送编号；插件交回来的
///   长字符串若是它见过的，也只交编号。几千字的系统提示每次只传一次。
/// - 插件源码第一次载入时编成字节码，之后（引擎重启）直接用字节码。
/// - 用到才起 isolate，空闲 [JsHost.idle] 后收掉；某次调用超时就整个杀掉，下次用到再起。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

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

  void _register(PluginScope scope, JsHost host, _Member member) => scope.interceptInGroup<A, R>(method, host, member);

  Future<Object?> _run(
    JsHost host,
    List<_Member> members,
    Object? args,
    Future<Object?> Function(Object? args) next,
    void Function(Object? member, Object error) failed,
  ) async {
    final a = args as A;
    final kinds = members.map((m) => m.kind).toSet();
    final failedIds = <int>[];

    void report(List<int> ids) {
      for (final m in members) {
        if (ids.contains(m.layer)) failed(m, StateError('${m.plugin.id} 在 ${method.name} 里出错'));
      }
    }

    // 只改结果：先往里走完，再一趟交给 JS。
    if (kinds.length == 1 && kinds.first == 'after') {
      final inner = await next(a) as R;
      final (out, bad) = await host._exec('after1', members, encodeArgs(a), encodeResult(inner), null);
      failedIds.addAll(bad);
      report(failedIds);
      return decodeResult(out, inner);
    }
    // 只改参数：一趟改完，再往里走。
    if (kinds.length == 1 && kinds.first == 'before') {
      final (out, bad) = await host._exec('before1', members, encodeArgs(a), null, null);
      report(bad);
      return next(decodeArgs(out, a));
    }
    R? inner;
    var reached = false;
    final (out, bad) = await host._exec('chain', members, encodeArgs(a), null, (json) async {
      final r = await next(decodeArgs(json, a)) as R;
      inner = r;
      reached = true;
      return encodeResult(r);
    });
    report(bad);
    if (!reached) throw StateError('JS 插件没有往里走就给了结果');
    return decodeResult(out, inner as R);
  }
}

class _Member {
  _Member(this.plugin, this.layer, this.kind, this.codec);

  final JsPlugin plugin;

  /// 在宿主里的编号：插件编号 × 1000 + 插件内第几个登记。
  final int layer;

  /// `intercept` / `after` / `before`
  final String kind;
  final JsCodec<dynamic, dynamic> codec;
}

/// JS 插件。[source] 是编译好的 JS（TSX 去类型后）。
class JsPlugin extends Plugin {
  JsPlugin({required this.id, required this.source, required this.codecs, required this.host, this.trust = Trust.user});

  @override
  final String id;
  @override
  final Trust trust;
  final String source;
  final JsHost host;

  /// 这个插件能碰到的服务方法，按名字。
  final Map<String, JsCodec<dynamic, dynamic>> codecs;

  int? _key;

  /// 载入（含编译或读字节码、跑顶层代码登记）花了多久（微秒）。
  int? startupMicros;

  @override
  Future<void> setup(PluginScope scope) async {
    final sw = Stopwatch()..start();
    final key = _key = await host._load(this);
    final regs = host._registrations[key]!;
    for (var i = 0; i < regs.length; i++) {
      final (kind, name) = regs[i];
      if (kind == 'on') continue; // 事件还没接
      final codec = codecs[name] ?? (throw PolicyError('$id 想包的 $name 不存在或不对插件开放'));
      codec._register(scope, host, _Member(this, key * 1000 + i, kind, codec));
    }
    startupMicros = sw.elapsedMicroseconds;
  }

  @override
  void dispose() {
    final key = _key;
    if (key != null) host._unload(key);
  }
}

/// 所有 JS 插件共用的后台 isolate。
class JsHost implements LayerGroup {
  JsHost({this.idle = const Duration(seconds: 30)});

  /// 多久没用就收掉 isolate。
  final Duration idle;

  Isolate? _isolate;
  SendPort? _worker;
  ReceivePort? _inbox;
  Future<void>? _starting;
  Timer? _idleTimer;
  var _busy = 0;

  final _sources = <int, String>{};
  final _bytecode = <int, Uint8List>{};
  final _registrations = <int, List<(String, String)>>{};
  final _loaded = <int>{};
  var _nextKey = 1;

  final _requests = <int, Completer<Object?>>{};
  final _nexts = <int, Future<Object?> Function(Object? args)>{};
  var _nextRequest = 0;

  /// isolate 起了几次（测试看懒启动、空闲收掉、超时重启）。
  int starts = 0;

  /// 最近一次起 isolate 花了多久（微秒）。
  int? lastStartMicros;

  bool get running => _isolate != null;

  Future<void> _ensureStarted() {
    if (_worker != null) return Future.value();
    return _starting ??= () async {
      final sw = Stopwatch()..start();
      final inbox = _inbox = ReceivePort();
      final port = Completer<SendPort>();
      inbox.listen((message) {
        switch (message) {
          case final SendPort p:
            port.complete(p);
          case ('reply', final int id, final Object? value):
            _requests.remove(id)?.complete(value);
          case ('error', final int id, final String error):
            _nexts.remove(id);
            _requests.remove(id)?.completeError(StateError(error));
          case ('next', final int id, final Object? args):
            final next = _nexts[id];
            if (next == null) return;
            next(args).then(
              (v) => _worker?.send(('nextResult', id, true, v)),
              onError: (Object e) => _worker?.send(('nextResult', id, false, '$e')),
            );
        }
      });
      _isolate = await Isolate.spawn(_work, inbox.sendPort);
      _worker = await port.future;
      starts++;
      // 重启后把载入过的插件按字节码装回去。
      for (final key in _loaded) {
        await _send(('load', 0, key, null, _bytecode[key]));
      }
      lastStartMicros = sw.elapsedMicroseconds;
      _starting = null;
    }();
  }

  Future<Object?> _send((String, int, Object?, Object?, Object?) message) {
    final id = ++_nextRequest;
    final c = Completer<Object?>();
    _requests[id] = c;
    _worker!.send((message.$1, id, message.$3, message.$4, message.$5));
    return c.future;
  }

  Future<T> _use<T>(Future<T> Function() work) async {
    _busy++;
    _idleTimer?.cancel();
    try {
      await _ensureStarted();
      return await work();
    } finally {
      _busy--;
      if (_busy == 0) _idleTimer = Timer(idle, _stop);
    }
  }

  Future<int> _load(JsPlugin plugin) => _use(() async {
    final key = _nextKey++;
    _sources[key] = plugin.source;
    final r = await _send(('load', 0, key, plugin.source, null)) as (Uint8List, String);
    _bytecode[key] = r.$1;
    _registrations[key] = [
      for (final m in (jsonDecode(r.$2) as List<dynamic>).cast<Map<String, dynamic>>())
        (m['kind'] as String, m['name'] as String),
    ];
    _loaded.add(key);
    return key;
  });

  void _unload(int key) {
    _loaded.remove(key);
    _bytecode.remove(key);
    _sources.remove(key);
    _registrations.remove(key);
    _worker?.send(('unload', 0, key, null, null));
  }

  Future<(Object?, List<int>)> _exec(
    String mode,
    List<_Member> members,
    Object? args,
    Object? result,
    Future<Object?> Function(Object? args)? next,
  ) => _use(() async {
    final layers = [for (final m in members) (m.layer, m.kind)];
    final id = _nextRequest + 1;
    if (next != null) _nexts[id] = next;
    try {
      final r = await _send((mode, 0, layers, args, result)) as (Object?, List<int>);
      return r;
    } finally {
      _nexts.remove(id);
    }
  });

  @override
  Future<Object?> runGroup(
    List<Object?> members,
    Object? args,
    Future<Object?> Function(Object? args) next,
    void Function(Object? member, Object error) failed,
  ) {
    final ms = members.cast<_Member>();
    return ms.first.codec._run(this, ms, args, next, failed);
  }

  /// 某次调用超时：卡住的 JS 要等引擎自己中断，干脆杀掉 isolate，下次用到再起。
  @override
  void onTimeout() => _stop();

  void _stop() {
    _idleTimer?.cancel();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _worker = null;
    _inbox?.close();
    _inbox = null;
    for (final c in _requests.values) {
      c.completeError(StateError('JS 引擎已停'));
    }
    _requests.clear();
    _nexts.clear();
  }

  void dispose() {
    _loaded.clear();
    _stop();
  }
}

/// JS 里的 SDK：登记、调用、next，长字符串按编号收发，要发给 Dart 的消息攒在 outbox。
const _prelude = r'''
var __handles = [], __regs = [], __outbox = [], __pending = {}, __S = {}, __I = new Map();
function __reg(kind, name, fn) { __handles.push(fn); __regs.push({ kind: kind, name: name }); }
function intercept(name, fn) { __reg('intercept', name, fn); }
function after(name, fn) { __reg('after', name, fn); }
function before(name, fn) { __reg('before', name, fn); }
function on(name, fn) { __reg('on', name, fn); }
function __registrations() { return JSON.stringify(__regs); }
function __rev(k, v) {
  if (v !== null && typeof v === 'object' && typeof v.$s === 'number') {
    if (typeof v.v === 'string') { __S[v.$s] = v.v; __I.set(v.v, v.$s); return v.v; }
    return __S[v.$s];
  }
  return v;
}
function __rep(k, v) {
  if (typeof v === 'string' && v.length >= 200) { var id = __I.get(v); if (id !== undefined) return { $s: id }; }
  return v;
}
function __forget() { __S = {}; __I = new Map(); }
function __drain() { var o = __outbox; __outbox = []; return JSON.stringify(o, __rep); }
function __call(call, handle, kind, argsJson, resultJson) {
  var args = JSON.parse(argsJson, __rev);
  var h = __handles[handle];
  var run;
  if (kind === 'after') { var result = JSON.parse(resultJson, __rev); run = function () { return h(result, args); }; }
  else if (kind === 'before') run = function () { return h(args); };
  else run = function () {
    return h(args, function (a) {
      return new Promise(function (resolve, reject) {
        __pending[call] = { resolve: resolve, reject: reject };
        __outbox.push({ t: 'next', call: call, args: a === undefined ? args : a });
      });
    });
  };
  Promise.resolve().then(run).then(
    function (v) { __outbox.push({ t: 'done', call: call, ok: true, value: v === undefined ? null : v }); },
    function (e) { __outbox.push({ t: 'done', call: call, ok: false, value: String(e && e.stack || e) }); });
}
function __next(call, ok, json) {
  var p = __pending[call]; delete __pending[call];
  if (ok) p.resolve(JSON.parse(json, __rev)); else p.reject(new Error(json));
}
''';

/// 后台 isolate 里一个插件的引擎与它的长字符串表。
class _Rt {
  _Rt(this.js);

  final QuickJsRuntime2 js;
  final known = <String, int>{};
  final byId = <int, String>{};
  var nextString = 0;
  var nextCall = 0;
  final done = <int, Completer<Object?>>{};
  final nexts = <int, Future<Object?> Function(Object? args)>{};

  static const _minLength = 200;
  static const _maxStrings = 2000;

  /// 编成 JSON 送进 JS：见过的长字符串换成编号，第一次见的带原文。
  String encode(Object? value) {
    if (known.length > _maxStrings) {
      known.clear();
      byId.clear();
      js.evaluate('__forget()');
    }
    Object? walk(Object? v) => switch (v) {
      final String s when s.length >= _minLength =>
        known.containsKey(s)
            ? {r'$s': known[s]}
            : () {
                final id = nextString++;
                known[s] = id;
                byId[id] = s;
                return {r'$s': id, 'v': s};
              }(),
      final Map<dynamic, dynamic> m => {for (final e in m.entries) e.key as String: walk(e.value)},
      final List<dynamic> l => [for (final x in l) walk(x)],
      _ => v,
    };
    return jsonEncode(walk(value));
  }

  /// JS 交回来的值：编号换回原文。
  Object? decode(Object? v) => switch (v) {
    final Map<dynamic, dynamic> m when m.length == 1 && m[r'$s'] is int => byId[m[r'$s']],
    final Map<dynamic, dynamic> m => {for (final e in m.entries) e.key as String: decode(e.value)},
    final List<dynamic> l => [for (final x in l) decode(x)],
    _ => v,
  };

  /// 跑完 JS 里攒下的任务，把 outbox 里的消息分发出去。
  void pump() {
    js.executePendingJobs();
    final r = js.evaluate('__drain()');
    if (r.isError) throw StateError(r.stringResult);
    if (r.stringResult == '[]') return;
    for (final m in (jsonDecode(r.stringResult) as List<dynamic>).cast<Map<String, dynamic>>()) {
      final id = m['call'] as int;
      switch (m['t']) {
        case 'next':
          final next = nexts[id];
          if (next == null) continue;
          next(decode(m['args'])).then(
            (v) {
              js.evaluate('__next($id, true, ${jsonEncode(encode(v))})');
              pump();
            },
            onError: (Object e) {
              js.evaluate('__next($id, false, ${jsonEncode('$e')})');
              pump();
            },
          );
        case 'done':
          nexts.remove(id);
          final c = done.remove(id);
          if (m['ok'] == true) {
            c?.complete(decode(m['value']));
          } else {
            c?.completeError(StateError('${m['value']}'));
          }
      }
    }
  }

  Future<Object?> call(int handle, String kind, Object? args, Object? result, Future<Object?> Function(Object?)? next) {
    final id = nextCall++;
    final c = Completer<Object?>();
    done[id] = c;
    if (next != null) nexts[id] = next;
    final a = jsonEncode(encode(args));
    final r = kind == 'after' ? jsonEncode(encode(result)) : 'null';
    final e = js.evaluate('__call($id, $handle, ${jsonEncode(kind)}, $a, $r)');
    if (e.isError) {
      done.remove(id);
      nexts.remove(id);
      return Future.error(StateError(e.stringResult));
    }
    pump();
    return c.future;
  }
}

void _work(SendPort reply) {
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  final rts = <int, _Rt>{};
  final nextResults = <int, Completer<Object?>>{};
  Uint8List? preludeBytecode;

  (Uint8List, String) load(int key, String? source, Uint8List? bytecode) {
    final js = QuickJsRuntime2(autoExecutePendingJobs: false, timeout: 5000);
    preludeBytecode ??= js.compile(_prelude, 'sdk.js');
    final p = js.evaluateBytecode(preludeBytecode!);
    if (p.isError) throw StateError('sdk.js：${p.stringResult}');
    final code = bytecode ?? js.compile(source!, 'plugin.js');
    final r = js.evaluateBytecode(code);
    if (r.isError) {
      js.dispose();
      throw StateError('plugin.js：${r.stringResult}');
    }
    js.executePendingJobs();
    rts[key]?.js.dispose();
    rts[key] = _Rt(js);
    return (code, js.evaluate('__registrations()').stringResult);
  }

  /// 跑 [layers] 里第 [i] 层起往里的部分。出错的一层当不存在。
  Future<Object?> chain(
    List<(int, String)> layers,
    int i,
    Object? args,
    Future<Object?> Function(Object? args) innermost,
    List<int> failed,
  ) async {
    if (i == layers.length) return innermost(args);
    final (layer, kind) = layers[i];
    final rt = rts[layer ~/ 1000];
    final handle = layer % 1000;
    Future<Object?> inward(Object? a) => chain(layers, i + 1, a, innermost, failed);
    if (rt == null) return inward(args);
    switch (kind) {
      case 'after':
        final inner = await inward(args);
        try {
          return await rt.call(handle, kind, args, inner, null);
        } on Object {
          failed.add(layer);
          return inner;
        }
      case 'before':
        Object? changed;
        try {
          changed = await rt.call(handle, kind, args, null, null);
        } on Object {
          failed.add(layer);
          changed = args;
        }
        return inward(changed);
      default:
        Future<Object?>? reached;
        Object? reachedArgs;
        Future<Object?> next(Object? a) => reached ??= inward(reachedArgs = a);
        try {
          return await rt.call(handle, kind, args, null, next);
        } on Object {
          failed.add(layer);
          return reached != null ? await reached! : inward(reachedArgs ?? args);
        }
    }
  }

  inbox.listen((message) async {
    switch (message) {
      case ('load', final int id, final int key, final String? source, final Uint8List? bytecode):
        try {
          reply.send(('reply', id, load(key, source, bytecode)));
        } on Object catch (e) {
          reply.send(('error', id, '$e'));
        }
      case ('unload', _, final int key, _, _):
        rts.remove(key)?.js.dispose();
      case ('nextResult', final int id, final bool ok, final Object? value):
        final c = nextResults.remove(id);
        if (ok) {
          c?.complete(value);
        } else {
          c?.completeError(StateError('$value'));
        }
      case (
        final String mode,
        final int id,
        final List<(int, String)> layers,
        final Object? args,
        final Object? result,
      ):
        final failed = <int>[];
        try {
          Object? out;
          switch (mode) {
            case 'after1':
              out = await chain(layers, 0, args, (_) async => result, failed);
            case 'before1':
              Object? last;
              await chain(layers, 0, args, (a) async => last = a, failed);
              out = last;
            default:
              out = await chain(layers, 0, args, (a) {
                final c = Completer<Object?>();
                nextResults[id] = c;
                reply.send(('next', id, a));
                return c.future;
              }, failed);
          }
          reply.send(('reply', id, (out, failed)));
        } on Object catch (e) {
          reply.send(('error', id, '$e'));
        }
    }
  });
}
