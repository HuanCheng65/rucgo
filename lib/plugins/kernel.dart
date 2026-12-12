/// 插件内核（技术验证）：App 里可替换的每一块都是一个带版本的服务方法，插件只有三种
/// 写法——提供实现（[PluginScope.provide]）、包住调用（[PluginScope.intercept]，洋葱
/// 模型）、订阅事件（[PluginScope.on]）。照 Cordis（Koishi、DeepSeek Harness 的内核）
/// 的思路：内核不知道「记忆」「自动模式」是什么，只认服务。
///
/// 规矩跟着服务走（[ServicePolicy]）：谁能提供、能怎么拦、拦截时限、超时与出错怎么办。
/// 插件停用时它登记的东西全部撤掉，调用自动回到内置实现。每次调用留一份追踪
/// （[CallTrace]），开发者模式里看「这一步经过了哪些插件、各花多久」。
library;

import 'dart:async';

/// 插件的来历。`builtin` 是 App 自带的（Dart 写），`user` 是用户或同学写的（TSX）。
enum Trust { builtin, user }

/// 包一层能做什么。
enum InterceptMode {
  /// 不许包。
  none,

  /// 只能看：参数、结果都按原样走，插件的返回值不用。
  observe,

  /// 能拦下（抛 [Blocked]），不能改参数和结果。
  restrict,

  /// 参数、结果都能改。
  full,
}

/// 一个服务的规矩。
class ServicePolicy {
  const ServicePolicy({
    this.provide = Trust.builtin,
    this.intercept = InterceptMode.full,
    this.userIntercept,
    this.timeout = const Duration(seconds: 2),
  });

  /// 至少什么来历才能提供实现。
  final Trust provide;

  /// App 自带插件能怎么包。
  final InterceptMode intercept;

  /// 用户插件能怎么包；为空时同 [intercept]。
  final InterceptMode? userIntercept;

  /// 一层拦截最多等多久。超时当这一层不存在（若它已经调过 next，就用 next 的结果）。
  final Duration timeout;

  InterceptMode modeFor(Trust trust) => trust == Trust.user ? (userIntercept ?? intercept) : intercept;
}

/// 一个服务方法：名字带版本，参数与结果有类型。
class Method<A, R> {
  const Method(this.name, {this.policy = const ServicePolicy()});

  final String name;
  final ServicePolicy policy;

  /// 用这个方法自己的类型参数调用：调用处推出来的类型可能更宽（如 `R?`），按它造的
  /// next 会对不上插件登记时的类型。
  Future<R> _invoke(Kernel kernel, A args) => kernel._run<A, R>(this, args);

  @override
  String toString() => name;
}

/// 一类事件。
class Event<E> {
  const Event(this.name);

  final String name;
}

/// 拦截器：拿到参数和「往里走一层」的 next。
typedef Interceptor<A, R> = FutureOr<R> Function(A args, Future<R> Function(A args) next);

/// 拦截器拦下了这次调用。[reason] 给用户看。
class Blocked implements Exception {
  const Blocked(this.reason);

  final String reason;

  @override
  String toString() => 'Blocked($reason)';
}

class PolicyError implements Exception {
  const PolicyError(this.message);

  final String message;

  @override
  String toString() => 'PolicyError($message)';
}

/// 一次调用经过的每一层。
class TraceStep {
  TraceStep(this.plugin, this.micros, this.outcome);

  final String plugin;
  final int micros;

  /// `ok` / `timeout` / `error: …` / `blocked: …` / `provider`
  final String outcome;

  @override
  String toString() => '$plugin ${micros}µs $outcome';
}

class CallTrace {
  CallTrace(this.method);

  final String method;
  final steps = <TraceStep>[];
}

/// 插件：[setup] 里用 scope 登记东西。
abstract class Plugin {
  String get id;
  Trust get trust;

  /// 登记服务、拦截、事件。可以是异步的（JS 插件要先起引擎）。
  FutureOr<void> setup(PluginScope scope);

  /// 停用时调用，释放插件自己的资源（引擎、端口）。登记的东西由内核撤，不用管。
  FutureOr<void> dispose() {}
}

class _Provider {
  _Provider(this.plugin, this.fn);

  final Plugin plugin;
  final Function fn;
}

class _Layer {
  _Layer(this.plugin, this.fn, this.mode, {this.group, this.member});

  final Plugin plugin;
  final Function? fn;
  final InterceptMode mode;
  final LayerGroup? group;
  final Object? member;
}

/// 能把相邻几层一次办完的宿主（JS 插件共用的 isolate）：内核把连着的、属于同一个
/// [LayerGroup] 的几层交给它一起跑，跨 isolate 只走一趟。
abstract class LayerGroup {
  /// 按顺序（外层在前）跑完 [members]，最里面调 [next]。[failed] 报告哪一层出了错
  /// （那一层当不存在，由宿主自己跳过）。返回最外层的结果。
  Future<Object?> runGroup(
    List<Object?> members,
    Object? args,
    Future<Object?> Function(Object? args) next,
    void Function(Object? member, Object error) failed,
  );

  /// 整组超时：宿主该重启引擎（卡住的 JS 要等到引擎自己中断才停）。
  void onTimeout();
}

class _Listener {
  _Listener(this.plugin, this.fn);

  final Plugin plugin;
  final Function fn;
}

/// 插件在 [Plugin.setup] 里拿到的口子。登记的每样东西都记在这个 scope 上，停用时一起撤。
class PluginScope {
  PluginScope._(this._kernel, this.plugin);

  final Kernel _kernel;
  final Plugin plugin;
  final _undo = <void Function()>[];

  void provide<A, R>(Method<A, R> method, FutureOr<R> Function(A args) impl) {
    if (plugin.trust.index > method.policy.provide.index) {
      throw PolicyError('${plugin.id} 不能提供 ${method.name}');
    }
    final p = _Provider(plugin, impl);
    final stack = _kernel._providers.putIfAbsent(method.name, () => []);
    stack.add(p);
    _undo.add(() => stack.remove(p));
  }

  void intercept<A, R>(Method<A, R> method, Interceptor<A, R> interceptor) {
    final mode = method.policy.modeFor(plugin.trust);
    if (mode == InterceptMode.none) throw PolicyError('${plugin.id} 不能包 ${method.name}');
    final layer = _Layer(plugin, interceptor, mode);
    final layers = _kernel._layers.putIfAbsent(method.name, () => []);
    layers.add(layer);
    _undo.add(() => layers.remove(layer));
  }

  /// 只改结果：内核先往里走完，再把结果交给插件。
  void after<A, R>(Method<A, R> method, FutureOr<R> Function(R result, A args) fn) =>
      intercept<A, R>(method, (a, next) async => fn(await next(a), a));

  /// 只改参数：插件改完参数，内核往里走。
  void before<A, R>(Method<A, R> method, FutureOr<A> Function(A args) fn) =>
      intercept<A, R>(method, (a, next) async => next(await fn(a)));

  /// 宿主用：登记一层由 [group] 统一执行的拦截（见 [LayerGroup]）。
  void interceptInGroup<A, R>(Method<A, R> method, LayerGroup group, Object? member) {
    final mode = method.policy.modeFor(plugin.trust);
    if (mode == InterceptMode.none) throw PolicyError('${plugin.id} 不能包 ${method.name}');
    final layer = _Layer(plugin, null, mode, group: group, member: member);
    final layers = _kernel._layers.putIfAbsent(method.name, () => []);
    layers.add(layer);
    _undo.add(() => layers.remove(layer));
  }

  void on<E>(Event<E> event, FutureOr<void> Function(E event) listener) {
    final l = _Listener(plugin, listener);
    final list = _kernel._listeners.putIfAbsent(event.name, () => []);
    list.add(l);
    _undo.add(() => list.remove(l));
  }
}

/// 内核：装插件、停插件、调服务、发事件。
class Kernel {
  /// 一个插件连续出错几次就停用。
  static const maxConsecutiveErrors = 3;

  final _providers = <String, List<_Provider>>{};
  final _layers = <String, List<_Layer>>{};
  final _listeners = <String, List<_Listener>>{};
  final _scopes = <String, PluginScope>{};
  final _errors = <String, int>{};

  /// 最近的调用追踪，调试页用。
  final traces = <CallTrace>[];
  static const _keepTraces = 50;

  /// 插件被自动停用时告诉外面（设置页给一句话）。
  void Function(String pluginId, Object error)? onAutoDisabled;

  bool isActive(String pluginId) => _scopes.containsKey(pluginId);

  /// 每装、撤一个插件加一。按会话缓存的东西（系统提示、工具）以它判断要不要重算。
  int get generation => _generation;
  var _generation = 0;

  Iterable<String> get active => _scopes.keys;

  Future<void> install(Plugin plugin) async {
    if (_scopes.containsKey(plugin.id)) return;
    final scope = PluginScope._(this, plugin);
    try {
      await plugin.setup(scope);
    } on Object {
      for (final undo in scope._undo.reversed) {
        undo();
      }
      rethrow;
    }
    _scopes[plugin.id] = scope;
    _errors[plugin.id] = 0;
    _generation++;
  }

  Future<void> uninstall(String pluginId) async {
    final scope = _scopes.remove(pluginId);
    if (scope == null) return;
    _generation++;
    for (final undo in scope._undo.reversed) {
      undo();
    }
    await scope.plugin.dispose();
  }

  /// 开关一个已知的插件：开着就装上，关着就撤掉。
  Future<void> setEnabled(Plugin plugin, bool enabled) => enabled ? install(plugin) : uninstall(plugin.id);

  void _failed(Plugin plugin, Object error) {
    final n = (_errors[plugin.id] ?? 0) + 1;
    _errors[plugin.id] = n;
    if (n >= maxConsecutiveErrors && plugin.trust == Trust.user) {
      unawaited(uninstall(plugin.id));
      onAutoDisabled?.call(plugin.id, error);
    }
  }

  void _succeeded(Plugin plugin) => _errors[plugin.id] = 0;

  /// 调一个服务方法：先按登记顺序一层层往里（先装的在最外层），最里面是最后提供的实现。
  Future<R> call<A, R>(Method<A, R> method, A args) => method._invoke(this, args);

  Future<R> _run<A, R>(Method<A, R> method, A args) {
    final providers = _providers[method.name];
    if (providers == null || providers.isEmpty) {
      throw StateError('没有插件提供 ${method.name}');
    }
    final provider = providers.last;
    final layers = [...?_layers[method.name]];
    final trace = CallTrace(method.name);
    traces.add(trace);
    if (traces.length > _keepTraces) traces.removeAt(0);

    Future<R> run(int i, A a) async {
      if (i == layers.length) {
        final sw = Stopwatch()..start();
        // 动态调用：call 的类型参数可能被推成更宽的（如 R?），不能按登记时的类型强转。
        final r = await (provider.fn as dynamic)(a) as R;
        trace.steps.add(TraceStep(provider.plugin.id, sw.elapsedMicroseconds, 'provider'));
        return r;
      }
      final layer = layers[i];
      if (layer.group != null) return _runGroup<A, R>(method, layers, i, a, run, trace);
      final dynamic fn = layer.fn;
      // 时限只算插件自己花的时间：往里走（next）的那段不算，免得慢的内层拖得外层全超时。
      final budget = _Budget(method.policy.timeout, timed: layer.plugin.trust != Trust.builtin);
      // next 至多真走一次：超时以后外层自己往里走时，复用插件已经发起的那一次。
      Future<R>? inner;
      A? innerArgs;
      Future<R> next(A nextArgs) {
        if (inner != null) return inner!;
        final passed = layer.mode == InterceptMode.full ? nextArgs : a;
        innerArgs = passed;
        budget.pause();
        return inner = run(i + 1, passed).whenComplete(budget.resume);
      }

      final sw = Stopwatch()..start();
      final R r;
      try {
        // App 自带的插件不计时（省下计时器的开销，约 0.2 ms 一层），用户插件才计。
        r = layer.plugin.trust == Trust.builtin
            ? await fn(a, next) as R
            : await budget.guard(Future.sync(() async => await fn(a, next) as R));
      } on Blocked catch (b) {
        if (inner != null && await _innerFailed(inner!)) rethrow;
        trace.steps.add(TraceStep(layer.plugin.id, budget.spentMicros, 'blocked: ${b.reason}'));
        if (layer.mode == InterceptMode.observe) return next(a);
        rethrow;
      } on TimeoutException {
        trace.steps.add(TraceStep(layer.plugin.id, sw.elapsedMicroseconds, 'timeout'));
        _failed(layer.plugin, TimeoutException('$method 超时'));
        return next(innerArgs ?? a);
      } on Object catch (e) {
        // 里面一层出的错（provider 或更内层）原样往外抛，不算这个插件的错。
        if (inner != null && await _innerFailed(inner!)) rethrow;
        trace.steps.add(TraceStep(layer.plugin.id, budget.spentMicros, 'error: $e'));
        _failed(layer.plugin, e);
        return next(innerArgs ?? a);
      }
      trace.steps.add(TraceStep(layer.plugin.id, budget.spentMicros, 'ok'));
      _succeeded(layer.plugin);
      if (layer.mode == InterceptMode.full) return r;
      // 只看或只能拦：结果按里面原样走，插件没往里走就替它走。
      return next(a);
    }

    return run(0, args);
  }

  /// 从第 [i] 层起，连着属于同一组的几层一起交给宿主。
  Future<R> _runGroup<A, R>(
    Method<A, R> method,
    List<_Layer> layers,
    int i,
    A a,
    Future<R> Function(int i, A a) run,
    CallTrace trace,
  ) async {
    final group = layers[i].group!;
    var j = i + 1;
    while (j < layers.length && identical(layers[j].group, group)) {
      j++;
    }
    final members = layers.sublist(i, j);
    final mode = members.first.mode;
    final names = members.map((l) => l.plugin.id).join('+');
    final budget = _Budget(method.policy.timeout * members.length, timed: true);
    Future<R>? inner;
    A? innerArgs;
    Future<Object?> next(Object? nextArgs) {
      if (inner != null) return inner!;
      final passed = mode == InterceptMode.full ? nextArgs as A : a;
      innerArgs = passed;
      budget.pause();
      return inner = run(j, passed).whenComplete(budget.resume);
    }

    final bad = <_Layer>{};
    void failed(Object? member, Object error) {
      for (final l in members) {
        if (identical(l.member, member)) {
          bad.add(l);
          _failed(l.plugin, error);
        }
      }
    }

    final R r;
    try {
      r = await budget.guard(group.runGroup([for (final l in members) l.member], a, next, failed)) as R;
    } on Blocked catch (b) {
      if (inner != null && await _innerFailed(inner!)) rethrow;
      trace.steps.add(TraceStep(names, budget.spentMicros, 'blocked: ${b.reason}'));
      if (mode == InterceptMode.observe) return next(a) as Future<R>;
      rethrow;
    } on TimeoutException {
      trace.steps.add(TraceStep(names, budget.spentMicros, 'timeout'));
      group.onTimeout();
      for (final l in members) {
        _failed(l.plugin, TimeoutException('$method 超时'));
      }
      return await next(innerArgs ?? a) as R;
    } on Object catch (e) {
      if (inner != null && await _innerFailed(inner!)) rethrow;
      trace.steps.add(TraceStep(names, budget.spentMicros, 'error: $e'));
      for (final l in members) {
        _failed(l.plugin, e);
      }
      return await next(innerArgs ?? a) as R;
    }
    trace.steps.add(
      TraceStep(names, budget.spentMicros, bad.isEmpty ? 'ok' : 'error: ${bad.map((l) => l.plugin.id).join('+')}'),
    );
    for (final l in members) {
      if (!bad.contains(l)) _succeeded(l.plugin);
    }
    if (mode == InterceptMode.full) return r;
    return await next(a) as R;
  }

  Future<bool> _innerFailed(Future<Object?> inner) async {
    try {
      await inner;
      return false;
    } on Object {
      return true;
    }
  }

  /// 发一个事件：各监听者各跑各的，出错只记在那个插件上，不影响发事件的一方。
  Future<void> emit<E>(Event<E> event, E value) async {
    final list = [...?_listeners[event.name]];
    await Future.wait([
      for (final l in list)
        Future.sync(() async => await (l.fn as dynamic)(value))
            .then((_) => _succeeded(l.plugin))
            .catchError((Object e) => _failed(l.plugin, e)),
    ]);
  }
}

/// 一层拦截的时限：往里走时暂停计时，里面回来后接着计。
class _Budget {
  _Budget(this.limit, {required this.timed}) {
    _sw.start();
    if (timed) _arm();
  }

  final bool timed;

  final Duration limit;
  final _sw = Stopwatch();
  final _expired = Completer<void>();
  Timer? _timer;
  var _done = false;

  int get spentMicros => _sw.elapsedMicroseconds;

  void _arm() {
    final left = limit - _sw.elapsed;
    _timer = Timer(left.isNegative ? Duration.zero : left, () {
      if (!_expired.isCompleted) _expired.complete();
    });
  }

  void pause() {
    _sw.stop();
    _timer?.cancel();
  }

  void resume() {
    if (_done) return;
    _sw.start();
    if (timed) _arm();
  }

  Future<T> guard<T>(Future<T> work) async {
    try {
      return await Future.any([work, _expired.future.then<T>((_) => throw TimeoutException('拦截超时', limit))]);
    } finally {
      _done = true;
      _timer?.cancel();
      _sw.stop();
    }
  }
}
