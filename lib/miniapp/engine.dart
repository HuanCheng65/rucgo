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
import 'package:flutter_qjs_next/flutter_qjs.dart';

import '../capabilities/capability.dart';
import '../net/gb18030.dart';
import 'dom/dom_host.dart';
import 'motion_values.dart';
import 'tree.dart';

export '../capabilities/capability.dart' show CapabilityError;

/// 办一个能力调用，失败抛 [CapabilityError]。
typedef CapabilityHandler = Future<Object?> Function(String name, Object? args);

typedef MiniLog = void Function(String level, String message);

/// 一步的耗时，给调试用。
class MiniStepTiming {
  const MiniStepTiming(this.jsUs, this.patchNodes);

  final int jsUs;
  final int patchNodes;
}

/// 应用设置页（SDK 的 `settings()`）那处界面的名字。
const settingsSurface = 'settings';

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

  /// 交给后台、还没回来的步数，与还在办的能力调用数。都为 0 就是这个应用没事做了。
  int _awaitingSteps = 0;
  int _inFlight = 0;
  final _idle = <Completer<void>>[];

  /// 应用里会动的数。让它们动的请求（`ui.motion`）在这里办，不算能力。
  late final motions = MiniMotions(onLog: _onLog);

  /// 当前的界面树。挂载完成前是 null。
  MiniNode? get root => _tree.root;

  /// 某处界面此刻的树：`app` 是应用自己，`page.*` 是它接管的 App 页面（见 [show]）。
  MiniNode? rootOf(String surface) => _tree.rootOf(surface);

  /// 应用出了不能继续的错（渲染抛异常、isolate 崩了）。
  String? get error => _error;
  String? _error;

  /// 最近一步的耗时。
  MiniStepTiming? get lastStep => _lastStep;
  MiniStepTiming? _lastStep;

  /// 起引擎、加载运行时与应用、挂载。应用代码有语法错误时 [error] 有值，不抛出。
  ///
  /// [mount] 为 false 时不画界面：只跑应用的顶层代码（短信监听、通知）和收尾，App 没开着
  /// 时收到短信、点了通知按钮用这个，跑完（见 [whenIdle]）就关。
  static Future<MiniAppHost> start({
    required String runtime,
    required String bundle,
    required CapabilityHandler capabilities,
    MiniLog? onLog,
    bool mount = true,
  }) async {
    final host = MiniAppHost._(capabilities, onLog);
    final ready = Completer<void>();
    host._inbox.listen((message) {
      if (host._disposed) return;
      switch (message) {
        case final SendPort worker:
          host._worker = worker;
          ready.complete();
        case ('step', final List<String> results, final int jsUs):
          host._awaitingSteps--;
          for (final json in results) {
            host._onStep(json, jsUs);
            if (host._error != null) break;
          }
          host._checkIdle();
        case ('inspect', final String json):
          final waiting = host._inspecting;
          host._inspecting = null;
          waiting?.complete(jsonDecode(json) as Map<String, Object?>);
        case ('tryWraps', final String json):
          final waiting = host._trying;
          host._trying = null;
          waiting?.complete(jsonDecode(json) as Map<String, Object?>);
        case ('fatal', final String text):
          host._awaitingSteps--;
          host._fail(text);
          host._checkIdle();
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
    host._send(mount ? ('mount', 'app', null) : ('boot',));
    return host;
  }

  void _send(Object message) {
    if (_error != null || _disposed) return;
    final worker = _worker;
    if (worker == null) return;
    _awaitingSteps++;
    worker.send(message);
  }

  /// 开始画一处界面。[data] 是 App 页面交给它的数据。
  void show(String surface, [Object? data]) => _send(('mount', surface, jsonEncode(data)));

  /// 页面交给它的数据变了。
  void pageData(String surface, Object? data) => _send(('pageData', surface, jsonEncode(data)));

  /// 这处界面不显示了，应用照旧开着。
  void hide(String surface) => _send(('unmount', surface));

  /// 用户点了这个应用通知上的按钮。
  void action(String id) => _send(('action', id));

  /// 用户点了应用放在 App 页面里的按钮（见 wrap_taps.dart）。
  void tap(String id) {
    _tappedAt = DateTime.now();
    action(id);
  }

  /// 检查模式：应用顶层声明了什么（渠道、短信条件、磁贴、定时）、对外接口有哪些。
  /// 写应用时检查用；出错或已关时给空表。
  Future<Map<String, Object?>> inspect() {
    final worker = _worker;
    if (worker == null || _error != null || _disposed) return Future.value(const {});
    final c = _inspecting ??= Completer<Map<String, Object?>>();
    worker.send(('inspect',));
    return c.future;
  }

  Completer<Map<String, Object?>>? _inspecting;

  /// 检查模式：应用的每个 wrap 拿 [samples]（包装点 → 几份数据）各画一遍。交回包装点 →
  /// [{props, tree | error, wrote}]。应用没有 wrap、出错或已关时给空表。
  Future<Map<String, Object?>> tryWraps(Map<String, List<Object?>> samples) {
    final worker = _worker;
    if (worker == null || _error != null || _disposed) return Future.value(const {});
    final c = _trying ??= Completer<Map<String, Object?>>();
    worker.send(('tryWraps', jsonEncode(samples)));
    return c.future;
  }

  Completer<Map<String, Object?>>? _trying;

  /// 有新短信等：叫应用再看一眼。
  void wake() => _send(('wake',));

  /// 用户最近一次点按应用里的东西是什么时候。列表要行、改值不算。
  DateTime? _tappedAt;

  /// 用户刚点了应用里的按钮：拒绝过的权限，这时应用才能请 App 再问一次。
  bool get justTapped => switch (_tappedAt) {
    null => false,
    final at => DateTime.now().difference(at) < const Duration(seconds: 1),
  };

  /// 用户操作或列表要行。[surface] 是在哪处界面上。
  void event(int handler, [Object? value, String surface = 'app']) {
    if (value == null) _tappedAt = DateTime.now();
    _send(('event', handler, value == null ? null : jsonEncode(value), surface));
  }

  /// 等到应用没事可做（没有待跑的步、没有在办的能力调用），最多等 [timeout]。出错也算完。
  Future<void> whenIdle({Duration timeout = const Duration(seconds: 20)}) {
    if (_isIdle) return Future.value();
    final c = Completer<void>();
    _idle.add(c);
    return c.future.timeout(timeout, onTimeout: () => _idle.remove(c));
  }

  bool get _isIdle =>
      _error != null || _disposed || (_awaitingSteps <= 0 && _inFlight == 0 && _shortTimers.isEmpty);

  /// 应用开的计时器（setTimeout / setInterval），编号 → Timer。
  final _timers = <int, Timer>{};

  /// 不长的一次性计时器（≤ [shortTimer]）：等它到点也算「还有事」，`rucgo run` 里
  /// await new Promise(r => setTimeout(r, 100)) 这类才等得到。重复的、长的不算，免得后台一直不收。
  final _shortTimers = <int>{};
  static const shortTimer = Duration(seconds: 5);

  void _timer(int id, int ms, bool repeat) {
    _timers.remove(id)?.cancel();
    _shortTimers.remove(id);
    if (ms < 0) return;
    final delay = Duration(milliseconds: ms);
    if (repeat) {
      _timers[id] = Timer.periodic(delay, (_) {
        // 上一跳还没跑完就不再排：后台卡住时不堆积。
        if (_awaitingSteps <= 0) _send(('timer', id));
      });
    } else {
      if (delay <= shortTimer) _shortTimers.add(id);
      _timers[id] = Timer(delay, () {
        _timers.remove(id);
        _shortTimers.remove(id);
        _send(('timer', id));
        _checkIdle();
      });
    }
  }

  void _checkIdle() {
    if (!_isIdle) return;
    final waiting = [..._idle];
    _idle.clear();
    for (final c in waiting) {
      if (!c.isCompleted) c.complete();
    }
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
    for (final t in (result['timers'] as List<Object?>? ?? const [])) {
      final [id, ms, repeat] = t! as List<Object?>;
      _timer(id! as int, (ms! as num).toInt(), repeat! as bool);
    }
    for (final c in (result['calls'] as List<Object?>? ?? const [])) {
      final [id, name, args] = c! as List<Object?>;
      _run(id! as int, name! as String, args);
    }
    if (nodes > 0 || result['patch'] != null) notifyListeners();
  }

  Future<void> _run(int id, String name, Object? args) async {
    _inFlight++;
    Object? result;
    var ok = true;
    try {
      // 能力途中送来的（ai.generate 流式的字）交给 JS 那边这一次调用的监听。
      result = name == 'ui.motion'
          ? await motions.run(args! as Map<String, Object?>)
          : await withCapabilityEmit((data) => _send(('emit', id, jsonEncode(data))), () => _capabilities(name, args));
    } on CapabilityError catch (e) {
      ok = false;
      result = e.toJson();
    } catch (e) {
      ok = false;
      result = CapabilityError(CapabilityError.failed, '$e').toJson();
    }
    // 先记下要回来的一步，再减在办的数，免得中间看起来像没事了。
    _send(('resolve', id, ok, jsonEncode(result)));
    _inFlight--;
    _checkIdle();
  }

  void _cancelTimers() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _shortTimers.clear();
  }

  void _fail(String text) {
    _cancelTimers();
    _error = text;
    _onLog?.call('error', text);
    notifyListeners();
    _checkIdle();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimers();
    motions.dispose();
    _worker?.send(null);
    _inbox.close();
    _errors.close();
    // 应用卡在死循环里时，上面那条消息永远收不到。
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _checkIdle();
    super.dispose();
  }
}

/// 检查模式收集的东西：顶层声明（渠道、短信条件、磁贴、定时）与对外接口。与 build.mjs 一致。
const _inspect = '''(function () {
  var declared = globalThis.__rucgoDeclarations || { sms: [], tile: false };
  if (declared.settings && typeof globalThis.App !== 'function') declared.home = false;
  var exports = {}, app = globalThis.__app || {};
  for (var name in app) {
    var v = app[name];
    if (v && v.kind === 'view') exports[name] = { kind: 'view', describe: v.describe, type: v.type && v.type.json, card: v.card || undefined };
    if (v && v.kind === 'action') exports[name] = { kind: 'action', describe: v.describe, input: v.input && v.input.json, output: v.output && v.output.json || undefined, consequence: v.consequence, always: v.always || undefined, card: v.card || undefined, replies: true };
  }
  return JSON.stringify({ declared: declared, exports: exports });
})()''';

/// 应用里能用的 Web 标准接口：fetch 要的 Headers、Request、Response、URL、AbortController、
/// 流与 Blob/FormData，加 TextEncoder/TextDecoder。fetch 本身由 runtime.js 接到 net.fetch 能力上，
/// 不用库里直接联网的那个。
const miniAppWebApis = JsWebApis(modules: {JsWebModule.http, JsWebModule.encoding, JsWebModule.blob});

/// 接上 runtime.js 要的宿主函数（GBK 解码、网页解析）。应用跑在哪份引擎里都要接：这里的后台
/// isolate，和界面线程只画 wrap 的那份（见 plugins/miniapp_plugin.dart）。
void installMiniAppHost(QuickJsRuntime2 js) {
  // new TextDecoder('gbk') 解码交给 Dart（runtime.js 里的 TextDecoder 调它）：[字节, 流式, 严格]
  // → [文字, 末尾没解完的字节数]，出错且严格时是 null。
  js.onMessage('rucgo.gb18030', (args) {
    final [bytes, stream, fatal] = args as List;
    try {
      final r = decodeGb18030(bytes as List<int>, stream: stream == true, fatal: fatal == true);
      return [r.text, r.pending];
    } on FormatException {
      return null;
    }
  });
  // DOMParser 背后的解析与查询（runtime.js 里的 DOMParser 调它），见 [DomHost]。
  final dom = DomHost();
  js.onMessage('rucgo.dom', (message) {
    if (message case ['gc']) {
      js.runGC();
      return null;
    }
    return dom.handle(message);
  });
}

/// 后台 isolate。
void _work((SendPort, String, String) args) {
  final (reply, runtime, bundle) = args;
  // 异步任务由这里按步骤显式排空；单次调用超过 5 秒（用户代码死循环之类）就中断，报成 fatal。
  final js = QuickJsRuntime2(autoExecutePendingJobs: false, timeout: 5000, webApis: miniAppWebApis);
  installMiniAppHost(js);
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
  // 顶层代码排下的异步任务（如测试文件登记完再跑）先跑掉，日志随第一步交回。
  js.executePendingJobs();

  // 一步：跑 [code]，再把它排下的 Promise 回调跑掉，回调里又发了能力调用、改了状态的，
  // 再收一次尾，直到没有新东西。不跑的话，比如点按钮时 fetch（它在 then 里才发 net.fetch）
  // 的调用要等下一步才交出去，没有下一步就一直等着。
  void step(String code) {
    final sw = Stopwatch()..start();
    final results = <String>[];
    var next = code;
    for (var round = 0; round < 20; round++) {
      final r = js.evaluate(next);
      if (r.isError) {
        reply.send(('fatal', r.stringResult));
        return;
      }
      results.add(r.stringResult);
      js.executePendingJobs();
      if (js.evaluate('__busy()').stringResult != '1') break;
      next = '__settle()';
    }
    reply.send(('step', results, sw.elapsedMicroseconds));
  }

  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  inbox.listen((message) {
    switch (message) {
      case ('mount', final String surface, final String? data):
        step('__mount(${jsonEncode(surface)}, ${jsonEncode(data ?? 'null')})');
      case ('pageData', final String surface, final String data):
        step('__pageData(${jsonEncode(surface)}, ${jsonEncode(data)})');
      case ('unmount', final String surface):
        step('__unmount(${jsonEncode(surface)})');
      case ('boot',):
        step('__boot()');
      case ('wake',):
        step('__wake()');
      case ('event', final int id, final String? value, final String surface):
        step('__event($id, ${value == null ? 'undefined' : jsonEncode(value)}, ${jsonEncode(surface)})');
      case ('timer', final int id):
        final r = js.evaluate('__timer($id)');
        if (r.isError) {
          reply.send(('fatal', r.stringResult));
          return;
        }
        js.executePendingJobs();
        step('__settle()');
      case ('action', final String id):
        step('__action(${jsonEncode(id)})');
      case ('emit', final int id, final String json):
        final r = js.evaluate('__emit($id, ${jsonEncode(json)})');
        if (r.isError) {
          reply.send(('fatal', r.stringResult));
          return;
        }
        js.executePendingJobs();
        step('__settle()');
      case ('inspect',):
        final r = js.evaluate(_inspect);
        reply.send(('inspect', r.isError ? '{}' : r.stringResult));
      case ('tryWraps', final String samples):
        final r = js.evaluate('typeof __tryWraps === "function" ? __tryWraps(${jsonEncode(samples)}) : "{}"');
        reply.send(('tryWraps', r.isError ? '{}' : r.stringResult));
      case ('resolve', final int id, final bool ok, final String json):
        final r = js.evaluate('__resolve($id, $ok, ${jsonEncode(json)})');
        if (r.isError) {
          reply.send(('fatal', r.stringResult));
          return;
        }
        js.executePendingJobs();
        step('__settle()');
      case null:
        inbox.close();
        js.dispose();
    }
  });
}
