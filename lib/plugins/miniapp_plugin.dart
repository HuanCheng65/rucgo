/// 迷你应用改 App 的那部分（wrap / after / before）装进插件内核。
///
/// 同一个应用跑两份：
/// - 后台那份照旧（不出界面的 MiniAppHost，见 miniapp/background.dart）：存数据、调能力、
///   跑 after / before，以及 wrap 里按钮的处理函数。只有它写数据。
/// - 界面线程这份只画 wrap：载入同一份代码，`__surface` 为真，能力都不办；stored 读的是
///   存储的快照，后台那份每存一次推过来。wrap 是纯函数，按钮点了把（包装点、数据、第几个
///   处理函数）交给开着的那份，它照同样的数据重画一遍、找到那个函数跑；函数里 open、confirm 的
///   显示在用户正看着的页面上（见 miniapp/wrap_taps.dart）。
library;

import 'dart:async';
import 'dart:convert';

import '../capabilities/general/store.dart';
import '../miniapp/apps.dart';
import '../miniapp/engine.dart' show installMiniAppHost, miniAppWebApis;
import '../miniapp/hosts.dart';
import '../miniapp/wrap_taps.dart';
import '../agent/tool.dart' show AgentTool;
import 'agent_services.dart' show ToolOrder, agentSkills, agentTools;
import 'js_plugin.dart';
import 'kernel.dart';
import 'miniapp_page.dart';
import 'points.dart' show isPagePoint;
import 'replaceable.dart';

/// 界面线程这份在应用代码前面先跑的一段：标成只画、存储读快照、别的能力都挂着不回。
String _surfaceShim(Map<String, Object?> snapshot) =>
    '''
;(function (g) {
  g.__surface = true;
  var snap = ${jsonEncode(snapshot)};
  g.rucgo.call = function (name, args) {
    if (name === 'store.get@1') return Promise.resolve(snap[args.key] === undefined ? null : snap[args.key]);
    return new Promise(function () {});
  };
  var quiet = function () {};
  g.console = { log: quiet, warn: quiet, error: quiet };
})(globalThis);
''';

/// 应用在处理函数里调了 SDK 的 `stop`：这件事先别办。只有办理类操作认它，别处当出错。
class HookStopped implements Exception {
  const HookStopped(this.reason, {this.canContinue = false});

  final String reason;

  /// 用户看过原因以后可以照样办。
  final bool canContinue;

  @override
  String toString() => reason;
}

/// 把调用交给应用后台那份、等它交回结果（`plugin.return@1`，见 capabilities/general/hooks.dart）。
abstract final class MiniAppHookCalls {
  static var _next = 0;
  static final _waiting = <int, (String, Completer<Object?>)>{};

  static Future<Object?> call(
    String caller,
    void Function(int id) send, {
    Duration timeout = const Duration(seconds: 10),
  }) {
    final id = ++_next;
    final c = Completer<Object?>();
    _waiting[id] = (caller, c);
    send(id);
    // 正在问用户要不要给权限：等用户选完，再从头计时。
    Future<Object?> wait() => c.future.timeout(
      timeout,
      onTimeout: () => MiniAppHosts.asking(caller) ? wait() : throw TimeoutException('$caller 没有交回结果', timeout),
    );
    return wait().whenComplete(() => _waiting.remove(id));
  }

  /// 应用停用了：还没交回的都不等了。
  static void drop(String caller) {
    for (final e in [..._waiting.entries]) {
      if (e.value.$1 == caller) answer(caller, e.key, false, '应用已停用');
    }
  }

  /// 应用交回了第 [id] 次的结果。只认发给它的那次。
  static void answer(String caller, int id, bool ok, Object? value) {
    final w = _waiting[id];
    if (w == null || w.$1 != caller) return;
    _waiting.remove(id);
    if (ok) {
      w.$2.complete(value);
    } else if (value case {'stop': final String reason}) {
      w.$2.completeError(HookStopped(reason, canContinue: value['canContinue'] == true));
    } else {
      w.$2.completeError(StateError('$value'));
    }
  }
}

/// 一个改了 App 的迷你应用。
class MiniAppPlugin extends Plugin {
  MiniAppPlugin({
    required this.app,
    required this.manifest,
    required this.code,
    required this.snapshot,
    required this.host,
    required this.points,
    required this.codecs,
    required this.send,
    this.tools = const [],
    this.open,
  });

  final MiniAppManifest app;

  /// 编译出的清单：wraps（包装点名字）、hooks（[{kind, name}]，不装的那几处是 null）。
  final Map<String, Object?> manifest;

  /// 读 (runtime.js, 应用的包)。
  final Future<(String, String)> Function() code;

  /// 应用存储的快照（读一次；之后跟着 [CallerStores.changes]）。
  final Future<Map<String, Object?>> Function() snapshot;

  final JsHost host;

  /// App 开放的包装点。
  final Set<String> points;

  /// 开放给 after / before 的服务。
  final Map<String, JsHookCodec> codecs;

  /// 交给应用后台那份一个按钮编号（`wrap:…`、`hook:…`）。
  final Future<void> Function(String action) send;

  /// 给 Remi 的常驻工具（`action({ always: true })`）。
  final List<AgentTool> tools;

  /// 要一份开着的应用，画它接管的整页。为空（只测别的部分）时整页照旧。
  final OpenMiniApp? open;

  @override
  String get id => app.caller;

  @override
  Trust get trust => Trust.user;

  /// 图标、磁贴、底栏的格子不在这里：那几样由应用的入口占着（AppPlacePlugin）。
  @override
  Set<String> get replaces => {
    for (final id in (manifest['replaces'] as List<Object?>? ?? const []).whereType<String>())
      if (replaceablePlugins[id]?.place != true) id,
  };

  /// 主对话和自动任务都进，同一件事两边做法一样；代替的是只在主对话里有的（记忆），就只进主对话。
  @override
  Set<String> get conversations =>
      replaces.any((id) => replaceablePlugins[id]?.chat ?? false) ? const {'chat'} : const {'chat', 'task'};

  List<String> get wraps => [...?(manifest['wraps'] as List<Object?>?)?.whereType<String>()];

  /// 在 Remi 回答里画的卡片，各是一处包装点，名字只在这个应用里不重。
  late final cards = {...remiCardsOf(manifest).values};

  late final skills = skillsOf(manifest);

  /// index 是它在应用代码里的次序，按它叫应用。
  List<({int index, String kind, String name})> get hooks => [
    for (final (i, h) in (manifest['hooks'] as List<Object?>? ?? const []).indexed)
      if (h is Map<String, Object?>) (index: i, kind: h['kind']! as String, name: h['name']! as String),
  ];

  /// 编译时从代码里收出来的，内核只放行这些。
  @override
  Grants get grants => Grants(
    provide: {for (final h in hooks) if (h.kind == 'provide') h.name, if (tools.isNotEmpty) agentTools.name, if (skills.isNotEmpty) agentSkills.name},
    intercept: {for (final h in hooks) if (h.kind != 'provide') h.name},
    wrap: {...wraps, ...cards},
    replace: replaces,
  );

  JsPlugin? _surface;
  StreamSubscription<(String, Map<String, Object?>)>? _changes;
  StreamSubscription<(String, Map<String, Object?>)>? _keptChanges;

  /// 正在跑几个 after / before。
  var _calls = 0;

  /// 都跑完了叫一声。
  void Function()? _drained;
  static const _maxRedo = 3;
  Map<String, Object?> _pushed = const {};
  Kernel? _kernel;

  /// 界面线程这份（测试、调试看耗时用）。
  JsPlugin? get surface => _surface;

  @override
  Future<void> setup(PluginScope scope) async {
    _kernel = scope.kernel;
    if (tools.isNotEmpty) scope.contribute(agentTools, (_) => tools, order: ToolOrder.apps);
    if (skills.isNotEmpty) scope.contribute(agentSkills, (_) => skills, order: ToolOrder.apps);
    final kept = <(Service, void Function())>[];
    for (final h in hooks) {
      final codec = codecs[h.name] ?? (throw PolicyError('${app.id} 想改的 ${h.name} 不存在或不对应用开放'));
      final expire = codec.registerRemote(scope, h.kind, app.caller, (args, result) async {
        _calls++;
        try {
          Future<Object?> run() => MiniAppHookCalls.call(
            app.caller,
            // 应用起不来就当场算出错，不用等到超时。
            (call) => unawaited(
              send('hook:${h.index}\n${jsonEncode({'call': call, 'args': args, 'result': result})}').then(
                (_) {},
                onError: (Object e) => MiniAppHookCalls.answer(app.caller, call, false, e),
              ),
            ),
          );
          return await (h.kind == 'before' && h.name.startsWith('action.')
              ? MiniAppHosts.whileHooking(app.caller, run)
              : run());
        } finally {
          _calls--;
          if (_calls == 0) _drained?.call();
        }
      });
      if (codec.kept) kept.add((codec.method, expire));
    }
    if (kept.isNotEmpty) {
      void recompute() {
        for (final (service, expire) in kept) {
          expire();
          scope.changed(service);
        }
      }

      // 正在算的时候存的，分不清是处理函数自己存的还是用户这时改的：算完再补算一遍。补算时存的
      // 内容与上次一样就停；每次都存得不一样的（如计数），最多连着补 [_maxRedo] 遍。
      Map<String, Object?>? during;
      String? redone;
      var redos = 0;
      _keptChanges = CallerStores.changes.stream.listen((e) {
        if (e.$1 != app.caller) return;
        if (_calls > 0) {
          during = e.$2;
          return;
        }
        redos = 0;
        recompute();
      });
      _drained = () {
        final data = during;
        during = null;
        if (data == null || redos >= _maxRedo) return;
        final text = jsonEncode(data);
        if (text == redone) return;
        redone = text;
        redos++;
        recompute();
      };
    }
    for (final w in this.wraps) {
      if (!points.contains(w)) throw PolicyError('${app.id} 想包的界面 $w 不存在或不对应用开放');
    }
    // 整页由开着的那份应用画；小块才要界面线程这份。
    final open = this.open;
    for (final w in this.wraps) {
      if (open != null && isPagePoint(w)) scope.wrap(w, MiniAppPage(app: app, point: w, open: open));
    }
    final wraps = [for (final w in this.wraps) if (!isPagePoint(w)) w, ...cards];
    if (wraps.isEmpty) return;
    final (runtime, bundle) = await code();
    final data = await snapshot();
    _pushed = {...data};
    // 下面出错时内核撤掉已登记的，引擎要自己关。
    final surface = _surface = JsPlugin(
      id: app.caller,
      source: '$runtime\n${_surfaceShim(data)}\n$bundle',
      codecs: const {},
      host: host,
      wraps: {...wraps},
      // 载入整个应用（运行时 + SDK + 应用）比插件大：第一次可以慢些，之后每段照 4 ms。
      loadLimit: const Duration(milliseconds: 300),
      memoryLimit: 32 << 20,
      // 与后台那份一样有 URL、TextDecoder、DOMParser 这些：应用顶层用到时才载得进来。
      env: const JsEnv(webApis: miniAppWebApis, install: installMiniAppHost),
      onStalled: _revive,
      onWrapEvent: (context, point, props, handler, value) {
        final action = 'wrap:$point\n${jsonEncode({'props': props, 'handler': handler, 'value': value})}';
        // 应用起不来：和它在别处出错一样报给内核。
        unawaited((open == null ? send(action) : WrapTaps.tap(context, app, action, (at) => open(app, at))).then(
          (_) => _kernel?.reportSuccess(this, at: 'tap'),
          onError: (Object e) => _kernel?.reportFailure(this, e, at: 'tap'),
        ));
      },
    );
    try {
      await surface.setup(scope);
    } on Object {
      await surface.dispose();
      _surface = null;
      rethrow;
    }
    _changes = CallerStores.changes.stream.listen((e) {
      if (e.$1 == app.caller) _push(e.$2);
    });
  }

  /// 后台那份存了：改了的键推给界面这份，记住的界面作废，包过的组件重画。
  void _push(Map<String, Object?> data) {
    final surface = _surface;
    if (surface == null) return;
    final changed = [
      for (final e in data.entries)
        if (!identical(_pushed[e.key], e.value)) e.key,
    ];
    if (changed.isEmpty) return;
    _pushed = {...data};
    _set(surface, changed);
    _kernel?.touch();
  }

  void _set(JsPlugin surface, Iterable<String> keys) {
    final code = StringBuffer();
    for (final k in keys) {
      code.write('__surfaceSet(${jsonEncode(k)}, ${jsonEncode(jsonEncode(_pushed[k]))});');
    }
    surface.run(code.toString());
    surface.forget();
  }

  /// 画界面那份超时作废了（手机一时忙也会）：过一会儿重新起一份，不然加在页面上的东西就一直不见了。
  /// 总是超时的越等越久，几次以后不再试。
  void _revive() {
    if (_stalls >= _retryAfter.length) return;
    _reviving?.cancel();
    _reviving = Timer(_retryAfter[_stalls++], () {
      final surface = _surface;
      if (surface == null) return;
      try {
        surface.reload();
      } on Object {
        return _revive();
      }
      _set(surface, _pushed.keys);
      _kernel?.touch();
      // 之后一分钟都正常，就从头数。
      _reviving = Timer(const Duration(minutes: 1), () => _stalls = 0);
    });
  }

  static const _retryAfter = [
    Duration(milliseconds: 200),
    Duration(seconds: 1),
    Duration(seconds: 5),
    Duration(seconds: 30),
  ];
  var _stalls = 0;
  Timer? _reviving;

  @override
  Future<void> dispose() async {
    _drained = null;
    MiniAppHookCalls.drop(app.caller);
    _reviving?.cancel();
    await _changes?.cancel();
    await _keptChanges?.cancel();
    await _surface?.dispose();
    _surface = null;
  }
}
