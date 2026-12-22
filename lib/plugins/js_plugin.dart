/// 用 JS（TSX 编译后）写的插件（技术验证）。
///
/// 快路径：每个 JS 插件在调用方的 isolate 里有一份自己的 QuickJS，拿函数句柄同步调用，
/// 不跨 isolate、不拼源码。
///
/// 鲁棒性靠两层：
/// - 时限：插件每一段同步执行（调用本身、跑完它排下的 Promise 任务）最多 [JsPlugin.sliceLimit]
///   （4 ms，120 Hz 一帧是 8.3 ms），到点 QuickJS 自己中断。await 能力调用或 next 的时间不算。
///   超时的那一次当这一层不存在，插件标成「慢」，之后挪到后台 isolate（[JsHost]）跑，
///   时限放宽到 2 秒。所以一个慢插件最多让界面多卡一次。
/// - 内存：每个插件的 QuickJS 有内存上限，超了就是普通的出错，连续出错 3 次由内核停用。
///
/// 记住结果：`after` / `before` 的处理函数当作纯函数。JS 那边用 Proxy 记下这次读了参数的
/// 哪些字段、有没有读里面一层的结果；下次这些值都没变，就直接用上次的结果，不调 JS。
/// 读了当前时间（Date）或随机数的那次不记。插件自己的全局变量不算依赖：处理函数里不该
/// 靠它（和 React 组件一样）。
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

  /// 处理函数在别处跑（迷你应用后台那份）：[call] 交编好的参数（after 还有结果），拿回改过的。
  /// 只有 after / before。不记结果：处理函数会读参数以外的数据。
  void registerRemote(PluginScope scope, String kind, Future<Object?> Function(Object? args, Object? result) call) {
    switch (kind) {
      case 'after':
        scope.intercept<A, R>(method, (a, next) async {
          final inner = await next(a);
          return decodeResult(await call(encodeArgs(a), encodeResult(inner)), inner);
        });
      case 'before':
        scope.intercept<A, R>(method, (a, next) async => next(decodeArgs(await call(encodeArgs(a), null), a)));
      default:
        throw PolicyError('迷你应用只能用 after / before（$kind ${method.name}）');
    }
  }

  void _register(PluginScope scope, JsPlugin plugin, int handle, String kind) {
    final memo = _Memo();
    switch (kind) {
      case 'after':
        scope.intercept<A, R>(method, (a, next) async {
          final inner = await next(a);
          final ea = encodeArgs(a);
          final er = encodeResult(inner);
          final hit = memo.lookup(ea, er);
          if (!identical(hit, _miss)) return decodeResult(hit, inner);
          final o = plugin._call(handle, kind, ea, er, null);
          final out = o is _Out ? o : await o;
          memo.store(ea, er, out);
          return decodeResult(out.value, inner);
        });
      case 'before':
        scope.intercept<A, R>(method, (a, next) async {
          final ea = encodeArgs(a);
          var changed = memo.lookup(ea, null);
          if (identical(changed, _miss)) {
            final o = plugin._call(handle, kind, ea, null, null);
            final out = o is _Out ? o : await o;
            memo.store(ea, null, out);
            changed = out.value;
          }
          return next(decodeArgs(changed, a));
        });
      default:
        scope.intercept<A, R>(method, (a, next) async {
          R? inner;
          var reached = false;
          final out = await plugin._call(handle, kind, encodeArgs(a), null, (json) async {
            final r = await next(decodeArgs(json, a));
            inner = r;
            reached = true;
            return encodeResult(r);
          });
          if (!reached) throw StateError('JS 插件没有往里走就给了结果');
          return decodeResult(out.value, inner as R);
        });
    }
  }
}

/// 一次调用的结果，带上这次读过什么（[deps] 为空表示不能记）。
typedef _Out = ({Object? value, Map<String, dynamic>? deps});

const _miss = Object();

/// 一层 after / before / wrap 记住的结果：每条带上次的输入、读过的字段。after/before 只记
/// 最近一条；包装组件一屏有几十份不同的数据，记最近 [capacity] 条。
class _Memo {
  _Memo({this.capacity = 1});

  final int capacity;
  final _entries = <_Entry>[];

  void clear() => _entries.clear();

  Object? lookup(Object? args, Object? result) {
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e.matches(args, result)) {
        if (i > 0) {
          _entries
            ..removeAt(i)
            ..insert(0, e);
        }
        return e.out;
      }
    }
    return _miss;
  }

  void store(Object? args, Object? result, _Out out) {
    final d = out.deps;
    if (d == null || d['pure'] != true) return;
    _entries.insert(
      0,
      _Entry(args, result, (d['args'] as List<dynamic>?)?.cast<String>(), d['result'] == true, out.value),
    );
    if (_entries.length > capacity) _entries.removeLast();
  }
}

class _Entry {
  _Entry(this.args, this.result, this.keys, this.resultRead, this.out);

  final Object? args;
  final Object? result;
  final List<String>? keys;
  final bool resultRead;
  final Object? out;

  bool matches(Object? newArgs, Object? newResult) {
    if (resultRead && !_eq(newResult, result)) return false;
    final keys = this.keys;
    final old = args;
    if (keys == null || newArgs is! Map || old is! Map) return _eq(newArgs, old);
    for (final k in keys) {
      if (!_eq(newArgs[k], old[k])) return false;
    }
    return true;
  }

  static bool _eq(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final e in a.entries) {
        if (!b.containsKey(e.key) || !_eq(e.value, b[e.key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_eq(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }
}

/// JS 插件包住的一个界面组件：给数据，同步交回一棵界面树（迷你应用的节点格式
/// `{t, p, c}`，`Original` 节点是被包住的原生组件）。由 lib/plugins/ui.dart 画。
class JsWrapper {
  JsWrapper._(this.plugin, this.handle, this.point);

  final JsPlugin plugin;
  final int handle;
  final String point;
  final _memo = _Memo(capacity: 256);

  /// 插件树里的按钮被点了：[props] 是画这棵树时的数据，[handler] 是树里第几个处理函数。
  /// 插件没接（[JsPlugin.onWrapEvent] 为空）就什么都不做。
  void event(Object? props, int handler, Object? value) => plugin.onWrapEvent?.call(point, props, handler, value);

  /// 算出 [props] 这份数据的界面树。插件已挪到后台、处理函数是异步的，返回 null（画原样）；
  /// 出错或超时抛出（调用方报给内核，同样画原样）。
  Object? render(Object? props) {
    final hit = _memo.lookup(props, null);
    if (!identical(hit, _miss)) return hit;
    final local = plugin._local;
    if (local == null) return null;
    final FutureOr<_Out> r;
    try {
      r = local.call(handle, 'wrap', props, null, null);
    } on JsOverrun {
      // 挪到后台以后 build 里拿不到结果，画原样。
      plugin._demote();
      return null;
    }
    if (r is! _Out) {
      r.ignore();
      return null;
    }
    _memo.store(props, null, r);
    return r.value;
  }
}

/// 本线程这份 QuickJS 跑超时了。
class JsOverrun implements Exception {
  const JsOverrun(this.plugin);

  final String plugin;

  @override
  String toString() => 'JsOverrun($plugin)';
}

/// 编译用的引擎：没有时限，只在主 isolate 里编字节码。
class _Compiler {
  static QuickJsRuntime2? _js;
  static Uint8List? _sdk;

  static Uint8List compile(String source, String name) => (_js ??= QuickJsRuntime2()).compile(source, name);

  static Uint8List get prelude => _sdk ??= compile(_prelude, 'sdk.js');
}

/// 引擎里除了语言本身还给什么：[webApis]（URL、TextDecoder……），[install] 再接上宿主函数。
/// 挪到后台时一起带过去，所以 [install] 要是顶层函数。
class JsEnv {
  const JsEnv({this.webApis = const JsWebApis(), this.install});

  final JsWebApis webApis;
  final void Function(QuickJsRuntime2 js)? install;
}

/// JS 插件。[source] 是编译好的 JS（TSX 去类型后）。
class JsPlugin extends Plugin {
  JsPlugin({
    required this.id,
    required this.source,
    required this.codecs,
    required this.host,
    this.wraps = const {},
    this.trust = Trust.user,
    this.sliceLimit = const Duration(milliseconds: 4),
    this.loadLimit,
    this.memoryLimit = 16 << 20,
    this.env = const JsEnv(),
    this.onWrapEvent,
  });

  final JsEnv env;

  final int memoryLimit;

  /// 包出来的界面上点了按钮（见 [JsWrapper.event]）。迷你应用把它交给后台那份去跑。
  final void Function(String point, Object? props, int handler, Object? value)? onWrapEvent;

  final _wrappers = <String, JsWrapper>{};

  /// 插件读的数据（不在参数里的，比如迷你应用存的数据）变了：记住的界面都不算数了。
  void forget() {
    for (final w in _wrappers.values) {
      w._memo.clear();
    }
  }

  /// 在本线程这份里跑一段代码（比如把新数据推进去），按一段计时；已挪到后台就不跑，返回 false。
  bool run(String code) {
    final local = _local;
    if (local == null) return false;
    final ok = local._slice(() => local.js.evaluate(code).isError ? null : true) == true;
    if (local._broken) _demote();
    return ok;
  }

  /// 载入时顶层代码的时限，不给就和 [sliceLimit] 一样。
  final Duration? loadLimit;

  /// 这个插件能包的界面组件（包装点的名字）。
  final Set<String> wraps;

  @override
  final String id;
  @override
  final Trust trust;
  final String source;

  /// 慢插件挪去的后台。
  final JsHost host;

  /// 本线程每段同步执行的时限。
  final Duration sliceLimit;

  /// 这个插件能碰到的服务方法，按名字。
  final Map<String, JsCodec<dynamic, dynamic>> codecs;

  Uint8List? _bytecode;
  _Rt? _local;
  int? _remote;
  Future<int>? _moving;

  /// 已经挪到后台。
  bool get slow => _local == null;

  /// 载入（编译、建引擎、跑顶层代码登记）花了多久（微秒）。
  int? startupMicros;

  @override
  Future<void> setup(PluginScope scope) async {
    final sw = Stopwatch()..start();
    final code = _bytecode = _Compiler.compile(source, '$id.js');
    String regs;
    try {
      final rt = _local = _Rt.load(
        _Compiler.prelude,
        code,
        timeoutMs: sliceLimit.inMilliseconds - 1,
        memoryLimit: memoryLimit,
        env: env,
        sliceLimit: sliceLimit,
        loadLimit: loadLimit,
        intern: false,
        name: id,
      );
      regs = rt.registrations;
    } on Object {
      // 顶层代码就跑超了（或出错）：直接到后台试，后台再出错就真装不上。
      _local = null;
      final key = _remote = await (_moving = host._load(code, env));
      regs = host._registrations[key]!;
    }
    final list = (jsonDecode(regs) as List<dynamic>).cast<Map<String, dynamic>>();
    for (var i = 0; i < list.length; i++) {
      final kind = list[i]['kind'] as String;
      final name = list[i]['name'] as String;
      if (kind == 'on') continue; // 事件还没接
      if (kind == 'wrap') {
        if (!wraps.contains(name)) throw PolicyError('$id 想包的界面 $name 不存在或不对插件开放');
        scope.wrap(name, _wrappers[name] = JsWrapper._(this, i, name));
        continue;
      }
      final codec = codecs[name] ?? (throw PolicyError('$id 想包的 $name 不存在或不对插件开放'));
      codec._register(scope, this, i, kind);
    }
    startupMicros = sw.elapsedMicroseconds;
  }

  FutureOr<_Out> _call(int handle, String kind, Object? args, Object? result, Future<Object?> Function(Object?)? next) {
    final local = _local;
    if (local != null) {
      try {
        final r = local.call(handle, kind, args, result, next);
        if (r is _Out) return r;
        return r.catchError((Object e) {
          if (e is JsOverrun) _demote();
          throw e;
        });
      } on JsOverrun {
        _demote();
        rethrow;
      }
    }
    return _remoteCall(handle, kind, args, result, next);
  }

  Future<_Out> _remoteCall(
    int handle,
    String kind,
    Object? args,
    Object? result,
    Future<Object?> Function(Object?)? next,
  ) async {
    final key = _remote ??= await (_moving ??= host._load(_bytecode!, env));
    return host._call(key, handle, kind, args, result, next);
  }

  /// 挪到后台。释放引擎、起后台 isolate 都放到下一轮事件里，不压在已经超时的这一帧上。
  void _demote() {
    final local = _local;
    if (local == null) return;
    _local = null;
    Timer.run(() {
      local.dispose();
      _moving ??= host._load(_bytecode!, env);
    });
  }

  @override
  Future<void> dispose() async {
    _local?.dispose();
    _local = null;
    final moving = _moving;
    if (moving != null) host._unload(await moving);
  }
}

/// 慢插件共用的后台 isolate：用到才起，空闲 [idle] 后收掉，再用时按字节码装回去。
class JsHost {
  JsHost({this.idle = const Duration(seconds: 30)});

  final Duration idle;

  Isolate? _isolate;
  SendPort? _worker;
  ReceivePort? _inbox;
  Future<void>? _starting;
  Timer? _idleTimer;
  var _busy = 0;

  final _loaded = <int, (Uint8List, JsEnv)>{};
  final _registrations = <int, String>{};
  var _nextKey = 1;

  final _requests = <int, Completer<Object?>>{};
  final _nexts = <int, Future<Object?> Function(Object? args)>{};
  var _nextRequest = 0;

  /// isolate 起了几次。
  int starts = 0;

  bool get running => _isolate != null;

  Future<void> _ensureStarted() {
    if (_worker != null) return Future.value();
    return _starting ??= () async {
      final inbox = _inbox = ReceivePort();
      final port = Completer<SendPort>();
      inbox.listen((message) {
        switch (message) {
          case final SendPort p:
            port.complete(p);
          case ('reply', final int id, final Object? value):
            _nexts.remove(id);
            _requests.remove(id)?.complete(value);
          case ('error', final int id, final String error):
            _nexts.remove(id);
            _requests.remove(id)?.completeError(StateError(error));
          case ('next', final int id, final Object? args):
            final next = _nexts[id];
            if (next == null) return;
            next(args).then(
              (v) => _worker?.send((id, ('nextResult', true, v))),
              onError: (Object e) => _worker?.send((id, ('nextResult', false, '$e'))),
            );
        }
      });
      _isolate = await Isolate.spawn(_work, (inbox.sendPort, _Compiler.prelude));
      _worker = await port.future;
      starts++;
      for (final MapEntry(:key, value: (code, env)) in _loaded.entries) {
        await _send(('load', key, code, env), null);
      }
      _starting = null;
    }();
  }

  Future<Object?> _send(Object message, Future<Object?> Function(Object?)? next) {
    final id = ++_nextRequest;
    final c = Completer<Object?>();
    _requests[id] = c;
    if (next != null) _nexts[id] = next;
    _worker!.send((id, message));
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

  Future<int> _load(Uint8List bytecode, JsEnv env) => _use(() async {
    final key = _nextKey++;
    _registrations[key] = await _send(('load', key, bytecode, env), null) as String;
    _loaded[key] = (bytecode, env);
    return key;
  });

  void _unload(int key) {
    _loaded.remove(key);
    _registrations.remove(key);
    _worker?.send((0, ('unload', key)));
  }

  Future<_Out> _call(
    int key,
    int handle,
    String kind,
    Object? args,
    Object? result,
    Future<Object?> Function(Object?)? next,
  ) => _use(() async {
    final r = await _send(('call', key, handle, kind, args, result), next) as (Object?, Map<String, dynamic>?);
    return (value: r.$1, deps: r.$2);
  });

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

/// JS 里的 SDK：登记、调用、next；after / before 的参数包一层 Proxy 记下读了哪些字段；
/// 长字符串按编号收发（只在后台用）；要发给 Dart 的消息攒在 outbox。
const _prelude = r'''
var __handles = [], __regs = [], __outbox = [], __pending = {}, __S = {}, __I = new Map(), __interning = false, __impure = 0;
(function () {
  var now = Date.now, rnd = Math.random, D = Date;
  D.now = function () { __impure++; return now(); };
  Math.random = function () { __impure++; return rnd(); };
  Date = new Proxy(D, {
    construct: function (t, a, nt) { if (a.length === 0) __impure++; return Reflect.construct(t, a, nt); },
    apply: function (t, self, a) { __impure++; return Reflect.apply(t, self, a); },
  });
})();
function __reg(kind, name, fn) { __handles.push(fn); __regs.push({ kind: kind, name: name }); }
function intercept(name, fn) { __reg('intercept', name, fn); }
function after(name, fn) { __reg('after', name, fn); }
function before(name, fn) { __reg('before', name, fn); }
function on(name, fn) { __reg('on', name, fn); }
function wrap(name, fn) { __reg('wrap', name, fn); }
// 界面：和迷你应用同一套组件，节点 {t, p, c}。Original 是被包住的原生组件。
function Original(props) {}
function Fragment(props) {}
function __kids(x, into) {
  if (x === null || x === undefined || x === false || x === true) return;
  if (Array.isArray(x)) { for (var i = 0; i < x.length; i++) __kids(x[i], into); return; }
  if (typeof x === 'string' || typeof x === 'number') { into.push({ t: 'Text', p: { text: String(x) } }); return; }
  into.push(x);
}
function h(type, props) {
  var c = [];
  for (var i = 2; i < arguments.length; i++) __kids(arguments[i], c);
  if (type === Fragment) return c;
  if (typeof type === 'function' && type !== Original) return type(Object.assign({}, props, { children: c }));
  var n = { t: type === Original ? 'Original' : type, p: props || {} };
  if (c.length) n.c = c;
  return n;
}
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
function __parse(s) { return s == null ? null : __interning ? JSON.parse(s, __rev) : JSON.parse(s); }
function __forget() { __S = {}; __I = new Map(); }
function __str(o) { return __interning ? JSON.stringify(o, __rep) : JSON.stringify(o); }
function __drain() { var o = __outbox; __outbox = []; return __str(o); }
function __isObj(v) { return v !== null && typeof v === 'object'; }
function __watch(v, live, mark) {
  if (!__isObj(v)) return v;
  return new Proxy(v, {
    get: function (t, k, r) { if (live.on) mark(k); return Reflect.get(t, k, r); },
    has: function (t, k) { if (live.on) mark(k); return Reflect.has(t, k); },
    ownKeys: function (t) { if (live.on) mark('*'); return Reflect.ownKeys(t); },
    getOwnPropertyDescriptor: function (t, k) { if (live.on) mark(k); return Reflect.getOwnPropertyDescriptor(t, k); },
  });
}
function __call(call, handle, kind, argsJson, resultJson) {
  var raw = __parse(argsJson), h = __handles[handle], keys = {}, res = { read: false }, live = { on: true }, c0 = __impure;
  var run;
  if (kind === 'intercept') {
    run = function () {
      return h(raw, function (a) {
        return new Promise(function (resolve, reject) {
          __pending[call] = { resolve: resolve, reject: reject };
          __outbox.push({ t: 'next', call: call, args: a === undefined ? raw : a });
        });
      });
    };
  } else {
    var args = __watch(raw, live, function (k) { if (typeof k === 'string') keys[k] = 1; else keys['*'] = 1; });
    if (kind === 'after') {
      var r = __parse(resultJson);
      if (!__isObj(r)) res.read = true;
      var result = __watch(r, live, function () { res.read = true; });
      run = function () { return h(result, args); };
    } else if (kind === 'wrap') run = function () { return h(args, Original); };
    else run = function () { return h(args); };
  }
  function deps() {
    live.on = false;
    if (kind === 'intercept') return null;
    return { args: __isObj(raw) && !keys['*'] ? Object.keys(keys) : null, result: res.read, pure: __impure === c0 };
  }
  function fail(e) { live.on = false; return { t: 'done', call: call, ok: false, value: String(e && e.stack || e) }; }
  var v;
  try { v = run(); } catch (e) { return __str(fail(e)); }
  live.on = false;
  var thenable = v !== null && (typeof v === 'object' || typeof v === 'function') && typeof v.then === 'function';
  if (!thenable) return __str({ t: 'done', call: call, ok: true, value: v === undefined ? null : v, deps: deps() });
  // 异步的处理函数：等它完成，结果放进 outbox。
  live.on = true;
  Promise.resolve(v).then(
    function (x) { var d = deps(); __outbox.push({ t: 'done', call: call, ok: true, value: x === undefined ? null : x, deps: d }); },
    function (e) { __outbox.push(fail(e)); });
  return '';
}
function __next(call, ok, json) {
  var p = __pending[call]; delete __pending[call];
  if (ok) p.resolve(__parse(json)); else p.reject(new Error(json));
}
''';

/// 一个插件的引擎。主 isolate（快路径，有 [sliceLimit]）和后台 isolate 共用。
class _Rt {
  _Rt._(this.js, {required this.sliceLimit, required this.intern, required this.name}) {
    JSInvokable fn(String n) => js.evaluate(n).rawResult as JSInvokable;
    _callFn = fn('__call');
    _nextFn = fn('__next');
    _drainFn = fn('__drain');
    if (intern) js.evaluate('__interning = true');
  }

  static _Rt load(
    Uint8List prelude,
    Uint8List code, {
    required int timeoutMs,
    int? memoryLimit,
    JsEnv env = const JsEnv(),
    Duration? sliceLimit,
    Duration? loadLimit,
    required bool intern,
    required String name,
  }) {
    // 载入（顶层代码）可以比每段宽：迷你应用的包比插件大得多。载完再收紧到 [timeoutMs]。
    final loadMs = loadLimit == null ? timeoutMs : loadLimit.inMilliseconds - 1;
    final js = QuickJsRuntime2(
      autoExecutePendingJobs: false,
      timeout: loadMs,
      memoryLimit: memoryLimit,
      webApis: env.webApis,
    );
    env.install?.call(js);
    final sw = Stopwatch()..start();
    for (final b in [prelude, code]) {
      final r = js.evaluateBytecode(b);
      if (r.isError) {
        js.dispose();
        throw StateError(r.stringResult);
      }
    }
    js.executePendingJobs();
    final limit = loadLimit ?? sliceLimit;
    if (limit != null && sw.elapsed >= limit) {
      js.dispose();
      throw JsOverrun(name);
    }
    if (loadMs != timeoutMs) js.setTimeout(timeoutMs);
    return _Rt._(js, sliceLimit: sliceLimit, intern: intern, name: name);
  }

  final QuickJsRuntime2 js;
  final Duration? sliceLimit;
  final bool intern;
  final String name;
  late final JSInvokable _callFn;
  late final JSInvokable _nextFn;
  late final JSInvokable _drainFn;

  String get registrations => js.evaluate('__registrations()').stringResult;

  var _broken = false;
  var _slowSlices = 0;
  var _nextCall = 0;
  final _done = <int, Completer<_Out>>{};
  final _nexts = <int, Future<Object?> Function(Object? args)>{};

  // 长字符串表（只在后台用：跨 isolate 时省得每次整段传）。
  final _known = <String, int>{};
  final _byId = <int, String>{};
  var _nextString = 0;

  String _encode(Object? value) {
    if (!intern) return jsonEncode(value);
    if (_known.length > 2000) {
      _known.clear();
      _byId.clear();
      js.evaluate('__forget()');
    }
    Object? walk(Object? v) => switch (v) {
      final String s when s.length >= 200 =>
        _known.containsKey(s)
            ? {r'$s': _known[s]}
            : () {
                final id = _nextString++;
                _known[s] = id;
                _byId[id] = s;
                return {r'$s': id, 'v': s};
              }(),
      final Map<dynamic, dynamic> m => {for (final e in m.entries) e.key as String: walk(e.value)},
      final List<dynamic> l => [for (final x in l) walk(x)],
      _ => v,
    };
    return jsonEncode(walk(value));
  }

  Object? _decode(Object? v) {
    if (!intern) return v;
    return switch (v) {
      final Map<dynamic, dynamic> m when m.length == 1 && m[r'$s'] is int => _byId[m[r'$s']],
      final Map<dynamic, dynamic> m => {for (final e in m.entries) e.key as String: _decode(e.value)},
      final List<dynamic> l => [for (final x in l) _decode(x)],
      _ => v,
    };
  }

  /// 处理函数是同步的就直接给结果（不排任务、不走 outbox）；异步的给 Future。
  /// 本线程跑超时抛 [JsOverrun]（同步）。
  FutureOr<_Out> call(int handle, String kind, Object? args, Object? result, Future<Object?> Function(Object?)? next) {
    if (_broken) throw JsOverrun(name);
    final id = _nextCall++;
    final a = _encode(args);
    final r = kind == 'after' ? _encode(result) : null;
    final c = _done[id] = Completer<_Out>();
    c.future.ignore(); // 同步给出结果或抛错时没人等它
    if (next != null) _nexts[id] = next;
    final ret = _slice(() => _callFn.invoke([id, handle, kind, a, r]) as String, drainIf: (r) => r.isEmpty);
    if (ret == null) {
      if (_broken) throw JsOverrun(name);
      return c.future;
    }
    if (ret.isNotEmpty) {
      _done.remove(id);
      _nexts.remove(id);
      final m = jsonDecode(ret) as Map<String, dynamic>;
      if (m['ok'] != true) throw StateError('${m['value']}');
      return (value: _decode(m['value']), deps: m['deps'] as Map<String, dynamic>?);
    }
    return c.future;
  }

  /// 跑一段同步执行：[body]、跑完 Promise 任务、有任务跑过就把 outbox 分发出去。
  /// 超过时限就整个引擎作废（[_broken]），返回 null。
  T? _slice<T>(T Function() body, {bool Function(T ret)? drainIf}) {
    if (_broken) return null;
    final sw = Stopwatch()..start();
    Object? error;
    T? ret;
    var ran = 0;
    try {
      ret = body();
      ran = js.executePendingJobs();
    } on Object catch (e) {
      error = e;
    }
    final limit = sliceLimit;
    if (limit != null) {
      // QuickJS 的时限按整毫秒、到点后再过一点才中断，所以给它少设 1 ms；被中断就是真超时。
      if ('$error'.contains('interrupted')) {
        _broken = true;
        _failAll(JsOverrun(name));
        return null;
      }
      // 跑完了但超了时限（多半是垃圾回收、第一次编译这类偶发的慢）：这次照用，连着 3 次都慢再挪。
      _slowSlices = sw.elapsed >= limit ? _slowSlices + 1 : 0;
      if (_slowSlices >= 3) _broken = true;
    }
    if (error != null) {
      _failAll(error);
      return null;
    }
    if (ran > 0 || drainIf == null || drainIf(ret as T)) _dispatch();
    return ret;
  }

  void _dispatch() {
    final out = _drainFn.invoke(const []) as String;
    if (out == '[]') return;
    for (final m in (jsonDecode(out) as List<dynamic>).cast<Map<String, dynamic>>()) {
      final id = m['call'] as int;
      switch (m['t']) {
        case 'next':
          final next = _nexts[id];
          if (next == null) continue;
          next(_decode(m['args'])).then(
            (v) => _slice(() => _nextFn.invoke([id, true, _encode(v)])),
            onError: (Object e) => _slice(() => _nextFn.invoke([id, false, '$e'])),
          );
        case 'done':
          _nexts.remove(id);
          final c = _done.remove(id);
          if (m['ok'] == true) {
            c?.complete((value: _decode(m['value']), deps: m['deps'] as Map<String, dynamic>?));
          } else {
            c?.completeError(StateError('${m['value']}'));
          }
      }
    }
  }

  void _failAll(Object error) {
    final calls = [..._done.values];
    _done.clear();
    _nexts.clear();
    for (final c in calls) {
      c.completeError(error);
    }
  }

  void dispose() {
    _failAll(StateError('$name 已停用'));
    for (final f in [_callFn, _nextFn, _drainFn]) {
      f.destroy();
    }
    js.dispose();
  }
}

void _work((SendPort, Uint8List) init) {
  final (reply, prelude) = init;
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  final rts = <int, _Rt>{};
  final nextResults = <int, Completer<Object?>>{};

  inbox.listen((message) async {
    final (int id, Object body) = message as (int, Object);
    switch (body) {
      case ('load', final int key, final Uint8List code, final JsEnv env):
        try {
          rts.remove(key)?.dispose();
          // 后台时限 2 秒（服务的默认时限）；卡住时 QuickJS 自己中断，isolate 不用杀。
          final rt = rts[key] = _Rt.load(prelude, code, env: env, timeoutMs: 2000, intern: true, name: 'plugin$key');
          reply.send(('reply', id, rt.registrations));
        } on Object catch (e) {
          reply.send(('error', id, '$e'));
        }
      case ('unload', final int key):
        rts.remove(key)?.dispose();
      case ('nextResult', final bool ok, final Object? value):
        final c = nextResults.remove(id);
        if (ok) {
          c?.complete(value);
        } else {
          c?.completeError(StateError('$value'));
        }
      case ('call', final int key, final int handle, final String kind, final Object? args, final Object? result):
        final rt = rts[key];
        if (rt == null) {
          reply.send(('error', id, '插件没有载入'));
          return;
        }
        try {
          final out = await rt.call(handle, kind, args, result, (a) {
            final c = Completer<Object?>();
            nextResults[id] = c;
            reply.send(('next', id, a));
            return c.future;
          });
          reply.send(('reply', id, (out.value, out.deps)));
        } on Object catch (e) {
          reply.send(('error', id, '$e'));
        }
    }
  });
}
