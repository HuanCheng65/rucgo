/// 插件内核：App 里可替换的每一块都是一个带版本的服务，插件只有三种写法——提供实现
/// （[PluginScope.provide]）、包住调用（[PluginScope.intercept]，洋葱模型）、订阅事件
/// （[PluginScope.on]）。照 Cordis（Koishi、DeepSeek Harness 的内核）的思路：内核不知道
/// 「记忆」「自动模式」是什么，只认服务。
///
/// 服务按交回结果的方式分四种：[Method] 异步交一次，[SyncMethod] 当场交（界面 build 里
/// 用），[ListMethod] 当场交、各插件各给几项合成一张列表，[StreamMethod] 边算边交。
///
/// 规矩跟着服务走（[ServicePolicy]）：谁能提供、能怎么拦、拦截时限、超时与出错怎么办。
/// 用户插件还只能碰清单里写了的（[Plugin.grants]）。
///
/// 只在一段对话里生效的插件装进 [Kernel.fork] 出来的内核：看得见全 App 的，互相看不见。
///
/// 要整个换掉一个插件，就在 [Plugin.replaces] 里写它的编号：代替它的启动以后，它登记的东西一样都
/// 看不见；代替它的停用、出错停用、删除，它自动回来，数据一直留着。
///
/// 插件停用时它登记的东西全部撤掉，调用自动回到内置实现。每次调用留一份追踪
/// （[CallTrace]），开发者模式里看「这一步经过了哪些插件、各花多久」。
library;

import 'dart:async';
import 'dart:collection';

import '../capabilities/general/files.dart' show PluginData;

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

/// 用户插件提供的实现出错时怎么办。App 自带的实现出错总是原样往外抛。
enum OnProviderError {
  /// 退回上一份实现。
  fallback,

  /// 停下，错误往外抛：再做一次有后果的（提交、扣款）用这个。
  stop,
}

/// 一个服务的规矩。
class ServicePolicy {
  const ServicePolicy({
    this.provide = Trust.builtin,
    this.intercept = InterceptMode.full,
    this.userIntercept,
    this.timeout = const Duration(seconds: 2),
    this.onProviderError = OnProviderError.fallback,
  });

  /// 至少什么来历才能提供实现。
  final Trust provide;

  /// App 自带插件能怎么包。
  final InterceptMode intercept;

  /// 用户插件能怎么包；为空时同 [intercept]。
  final InterceptMode? userIntercept;

  /// 一层拦截最多等多久。超时当这一层不存在（若它已经调过 next，就用 next 的结果）。
  final Duration timeout;

  final OnProviderError onProviderError;

  InterceptMode modeFor(Trust trust) => trust == Trust.user ? (userIntercept ?? intercept) : intercept;
}

/// 一个服务：名字带版本，规矩写在 [policy]。
sealed class Service {
  const Service(this.name, {this.policy = const ServicePolicy()});

  final String name;
  final ServicePolicy policy;

  @override
  String toString() => name;
}

/// 异步交一次结果的服务。
class Method<A, R> extends Service {
  const Method(super.name, {super.policy});

  /// 用这个方法自己的类型参数调用：调用处推出来的类型可能更宽（如 `R?`），按它造的
  /// next 会对不上插件登记时的类型。
  Future<R> _invoke(Kernel kernel, A args, CallTrace? trace) => kernel._run<A, R>(this, args, trace);
}

/// 当场交结果的服务，界面 build 里能直接读。没法给一层计时，所以包它的用户插件要自己
/// 有时限（JS 引擎每段 4 ms）。
class SyncMethod<A, R> extends Service {
  const SyncMethod(super.name, {super.policy});

  R _invoke(Kernel kernel, A args) => kernel._runSync<A, R>(this, args);

  /// 最里面那份结果。
  R _provided(Kernel kernel, A args) => kernel._provideSync<A, R>(this, args);
}

/// 几份实现合成一张列表的服务：每个插件各给几项。先按 [PluginScope.contribute] 的 order，
/// 同 order 按装的先后。一个插件出错只少它那几项。
class ListMethod<A, T> extends SyncMethod<A, List<T>> {
  const ListMethod(super.name, {required this.id, super.policy});

  /// 一项的名字。撞名时先给的留下，后来的不要：要换掉别人的一项，用 intercept。
  final String Function(T item) id;

  @override
  List<T> _provided(Kernel kernel, A args) => kernel._merge<A, T>(this, args);
}

/// 边算边交的服务。一层中途出错时，它还没交出去的部分按里面原样接上，不重新调用里面。
/// 里面那次走完或断了以后，一层可以再往里走一次（断线重发）。
/// 流没有时限，默认不让用户插件包。
class StreamMethod<A, T> extends Service {
  const StreamMethod(super.name, {super.policy = const ServicePolicy(userIntercept: InterceptMode.none)});

  Stream<T> _invoke(Kernel kernel, A args) => kernel._runStream<A, T>(this, args);
}

/// 一类事件。
class Event<E> {
  const Event(this.name);

  final String name;
}

/// 拦截器：拿到参数和「往里走一层」的 next。
typedef Interceptor<A, R> = FutureOr<R> Function(A args, Future<R> Function(A args) next);

typedef SyncInterceptor<A, R> = R Function(A args, R Function(A args) next);

typedef StreamInterceptor<A, T> = Stream<T> Function(A args, Stream<T> Function(A args) next);

/// 拦截器拦下了这次调用。[reason] 给用户看。
class Blocked implements Exception {
  const Blocked(this.reason, {this.by, this.canContinue = false});

  final String reason;

  /// 拦下的插件（[Plugin.id]）。办理类操作据此放它过去，见 action_services.dart。
  final String? by;

  /// 只是提醒：用户看过原因以后可以照样办。
  final bool canContinue;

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
  String toString() => '$plugin $microsµs $outcome';
}

class CallTrace {
  CallTrace(this.method);

  final String method;
  final steps = <TraceStep>[];

  /// 没有哪一层出错、超时。
  bool get clean => !steps.any((s) => s.outcome == 'timeout' || s.outcome.startsWith('error'));
}

/// 清单里写了能碰的东西，都是名字。
class Grants {
  const Grants({
    this.provide = const {},
    this.intercept = const {},
    this.wrap = const {},
    this.on = const {},
    this.replace = const {},
  });

  final Set<String> provide;
  final Set<String> intercept;
  final Set<String> wrap;
  final Set<String> on;

  /// 能整个代替的插件（[Plugin.id]）。
  final Set<String> replace;
}

/// 插件：[setup] 里用 scope 登记东西。
abstract class Plugin {
  String get id;
  Trust get trust;

  /// 清单。用户插件登记清单以外的东西会被拒绝，没有清单就什么都不许；App 自带的不看。
  Grants get grants => const Grants();

  /// 能进哪几种对话（`AgentProfile.id`），为空是哪种都进。进不去的对话里，它登记的东西一样都
  /// 看不见。用户装的默认只进主对话：自动任务在后台自己办事，写应用要的是固定的一套。
  Set<String>? get conversations => trust == Trust.user ? const {'chat'} : null;

  /// 要等哪些服务有人提供了才启动。提供的人走了，它也跟着停下，回来了再启动。
  Set<Service> get needs => const {};

  /// 整个代替哪几个插件（[Plugin.id]）。几个都代替同一个时，后装的生效。在代替它的进不去的对话里
  /// （[conversations]），被代替的照旧。
  Set<String> get replaces => const {};

  /// 至少什么来历的才能整个代替它。不写的只许可信的插件：对话循环、授权、办理换坏了 App 就不能用。开放给
  /// 应用代替的还要写进 [openPlugins]（replaceable.dart）。
  Trust get replaceableBy => Trust.builtin;

  /// 登记服务、拦截、事件。可以是异步的（JS 插件要先起引擎）。
  FutureOr<void> setup(PluginScope scope);

  /// 停用时调用，释放插件自己的资源（引擎、端口）。登记的东西由内核撤，不用管。
  FutureOr<void> dispose() {}
}

/// 插件登记的一样东西。
abstract interface class _Registered {
  Plugin get plugin;
}

class _Provider implements _Registered {
  _Provider(this.plugin, this.fn, [this.order = 0]);

  @override
  final Plugin plugin;
  final Function fn;
  final int order;
}

class _Layer implements _Registered {
  _Layer(this.plugin, this.fn, this.mode);

  @override
  final Plugin plugin;
  final Function fn;
  final InterceptMode mode;
}

class _Listener implements _Registered {
  _Listener(this.plugin, this.fn);

  @override
  final Plugin plugin;
  final Function fn;
}

/// 插件在 [Plugin.setup] 里拿到的口子。登记的每样东西都记在这个 scope 上，停用时一起撤。
class PluginScope {
  PluginScope._(this._kernel, this.plugin);

  final Kernel _kernel;
  final Plugin plugin;

  Kernel get kernel => _kernel;
  final _undo = <void Function()>[];

  /// 这个插件自己存在本机的东西：文件夹与设置。停用后留着，再启用还在。
  PluginData get data => _kernel.dataOf(plugin.id);

  void _granted(Set<String> Function(Grants grants) allowed, String name, String verb) {
    if (plugin.trust == Trust.user && !allowed(plugin.grants).contains(name)) {
      throw PolicyError('${plugin.id} 的清单里没有写要$verb $name');
    }
  }

  void _provide(Service service, Function impl, [int order = 0]) {
    if (plugin.trust.index > service.policy.provide.index) {
      throw PolicyError('${plugin.id} 不能提供 ${service.name}');
    }
    _granted((g) => g.provide, service.name, '提供');
    _add(_kernel._providers, service.name, _Provider(plugin, impl, order));
  }

  void _intercept(Service service, Function interceptor) {
    final mode = service.policy.modeFor(plugin.trust);
    if (mode == InterceptMode.none) throw PolicyError('${plugin.id} 不能包 ${service.name}');
    _granted((g) => g.intercept, service.name, '改');
    if (service is StreamMethod && mode != InterceptMode.full) {
      throw PolicyError('${service.name} 是边算边交的，只能整层包或不让包');
    }
    _add(_kernel._layers, service.name, _Layer(plugin, interceptor, mode));
  }

  void _add<T>(Map<String, List<T>> to, String name, T item) {
    final list = to.putIfAbsent(name, () => []);
    list.add(item);
    _kernel._bump(name);
    _undo.add(() {
      list.remove(item);
      _kernel._bump(name);
    });
  }

  /// 提供实现。几个插件都提供时，后装的生效；它停用后回到前一份。
  void provide<A, R>(Method<A, R> method, FutureOr<R> Function(A args) impl) => _provide(method, impl);

  void provideSync<A, R>(SyncMethod<A, R> method, R Function(A args) impl) {
    if (method is ListMethod) throw PolicyError('$method 是列表，用 contribute');
    _provide(method, impl);
  }

  void provideStream<A, T>(StreamMethod<A, T> method, Stream<T> Function(A args) impl) => _provide(method, impl);

  /// 往一张列表里加几项。[order] 小的在前，默认 0。
  void contribute<A, T>(ListMethod<A, T> method, List<T> Function(A args) items, {int order = 0}) =>
      _provide(method, items, order);

  /// 自己加进 [service] 的东西变了，读它的地方要重读。
  void changed(Service service) {
    _kernel._announced[service.name] = (_kernel._announced[service.name] ?? 0) + 1;
    _kernel._bump(service.name);
    _kernel.touch();
  }

  void intercept<A, R>(Method<A, R> method, Interceptor<A, R> interceptor) => _intercept(method, interceptor);

  void interceptSync<A, R>(SyncMethod<A, R> method, SyncInterceptor<A, R> interceptor) =>
      _intercept(method, interceptor);

  void interceptStream<A, T>(StreamMethod<A, T> method, StreamInterceptor<A, T> interceptor) =>
      _intercept(method, interceptor);

  /// 只改结果：内核先往里走完，再把结果交给插件。
  void after<A, R>(Method<A, R> method, FutureOr<R> Function(R result, A args) fn) =>
      intercept<A, R>(method, (a, next) async => fn(await next(a), a));

  /// 只改参数：插件改完参数，内核往里走。
  void before<A, R>(Method<A, R> method, FutureOr<A> Function(A args) fn) =>
      intercept<A, R>(method, (a, next) async => next(await fn(a)));

  /// 包住一个界面组件（见 lib/plugins/ui.dart）。[wrapper] 的样子由包装点自己定，内核只管
  /// 登记、排序（先装的在外层）和撤销。
  void wrap(String point, Object wrapper) {
    _granted((g) => g.wrap, point, '包');
    _add(_kernel._wraps, point, _Wrap(plugin, wrapper));
  }

  void on<E>(Event<E> event, FutureOr<void> Function(E event) listener) {
    _granted((g) => g.on, event.name, '订阅');
    _add(_kernel._listeners, event.name, _Listener(plugin, listener));
  }
}

class _Wrap implements _Registered {
  _Wrap(this.plugin, this.wrapper);

  @override
  final Plugin plugin;
  final Object wrapper;
}

/// 插件登记的是哪一种。
enum Registration { provide, intercept, wrap, on }

enum PluginState {
  running,
  starting,

  /// 等它要的服务有人提供（[Plugin.needs]）。
  waiting,

  /// 启动时出错了。
  failed,

  /// 被别的插件整个代替了。
  replaced,
}

/// 一个插件此刻的样子，见 [Kernel.inspect]。
class PluginStatus {
  const PluginStatus(this.plugin, {required this.state, required this.replacedBy, required this.registered});

  final Plugin plugin;
  final PluginState state;

  /// 代替它的插件。
  final String? replacedBy;

  /// 登记了哪些：服务、包装点、事件的名字。
  final Map<Registration, Set<String>> registered;
}

/// 一个装着的插件。[scope] 为空是在等它要的服务（[Plugin.needs]）。
class _Entry {
  _Entry(this.plugin);

  final Plugin plugin;
  PluginScope? scope;

  /// 还在 setup 里。
  var starting = false;

  /// 启动时出错了，不再试。
  var failed = false;
}

/// 内核：装插件、停插件、调服务、发事件。
class Kernel {
  Kernel({this.data}) : _parent = null, _admits = null;

  Kernel._fork(Kernel parent, this._admits) : _parent = parent, data = null {
    parent._changeListeners.add(_parentChanged);
  }

  /// 上一层。这里没有的服务往上找；一起用的（拦截、列表、包装）上一层的在前、在外。
  final Kernel? _parent;

  /// 各插件存东西的地方。没有给就放在内存里。
  final PluginData Function(String pluginId)? data;
  final _memoryData = <String, PluginData>{};

  /// 插件 [pluginId] 存东西的地方。
  PluginData dataOf(String pluginId) =>
      _parent?.dataOf(pluginId) ??
      data?.call(pluginId) ??
      (_memoryData[pluginId] ??= PluginData.memory());

  /// 上一层的哪些插件在这里看得见；为空是都看得见。
  final bool Function(Plugin plugin)? _admits;

  /// 开一个只管一段对话的内核：看得见这里装的（[admits] 答应的那些），装进它的插件外面看
  /// 不见。用完 [close]。
  Kernel fork({bool Function(Plugin plugin)? admits}) => Kernel._fork(this, admits);

  /// 停下这一层装的所有插件，不再跟着上一层变。
  Future<void> close() async {
    _parent?._changeListeners.remove(_parentChanged);
    await Future.wait([
      for (final id in [..._entries.keys]) uninstall(id),
    ]);
  }

  void _parentChanged() {
    _settle();
    _notify();
  }

  List<T> _all<T extends _Registered>(Map<String, List<T>> Function(Kernel k) of, String name) => [
    if (_parent?._all(of, name) case final above?)
      for (final item in above)
        if (_admits?.call(item.plugin) ?? true) item,
    ...?of(this)[name],
  ];

  /// 同 [_all]，去掉被整个代替了的插件登记的。
  List<T> _live<T extends _Registered>(Map<String, List<T>> Function(Kernel k) of, String name) {
    final hidden = _hidden;
    final all = _all(of, name);
    return hidden.isEmpty ? all : [for (final item in all) if (!hidden.containsKey(item.plugin.id)) item];
  }

  /// 哪个插件启动了、停了，每变一次加一。
  int get _starts => _ownStarts + (_parent?._starts ?? 0);
  var _ownStarts = 0;
  var _hiddenAt = -1;
  var _hiddenNow = const <String, String>{};

  /// 在这一层里被代替了的：编号 → 代替它的那个。
  Map<String, String> get _hidden {
    final at = _starts;
    if (at == _hiddenAt) return _hiddenNow;
    _hiddenAt = at;
    return _hiddenNow = _whoReplaces();
  }

  /// 这一层看得见的插件，照装的先后。
  Iterable<_Entry> get _visible => [
    for (final e in _parent?._visible ?? const <_Entry>[])
      if (_admits?.call(e.plugin) ?? true) e,
    ..._entries.values,
  ];

  Map<String, String> _whoReplaces() {
    final all = [..._visible];
    if (!all.any((e) => e.scope != null && e.plugin.replaces.isNotEmpty)) return const {};
    final out = <String, String>{};
    for (final (i, q) in all.indexed) {
      if (q.scope == null || q.plugin.replaces.isEmpty) continue;
      for (final (j, p) in all.indexed) {
        if (i == j) continue;
        final covers = q.plugin.replaces.contains(p.plugin.id) && q.plugin.trust.index <= p.plugin.replaceableBy.index;
        final covered = p.plugin.replaces.contains(q.plugin.id) && p.plugin.trust.index <= q.plugin.replaceableBy.index;
        // 互相代替、代替同一个的，后装的算数。
        final rivals = p.scope != null && (covered || p.plugin.replaces.any(q.plugin.replaces.contains));
        if (rivals ? i > j : covers) out[p.plugin.id] = q.plugin.id;
      }
    }
    return out;
  }

  /// [change] 让哪个插件启动、停下。被代替的跟着变了，读它们登记的东西的地方要重读。
  void _switch(void Function() change) {
    final before = _hidden;
    change();
    _ownStarts++;
    final after = _hidden;
    if (before.isEmpty && after.isEmpty) return;
    final moved = {
      for (final id in {...before.keys, ...after.keys})
        if (before.containsKey(id) != after.containsKey(id)) id,
    };
    if (moved.isEmpty) return;
    for (Kernel? k = this; k != null; k = k._parent) {
      for (final (kind, _) in k._registries) {
        for (final MapEntry(:key, :value) in kind.entries) {
          if (value.any((r) => moved.contains(r.plugin.id))) _bump(key);
        }
      }
    }
  }

  List<(Map<String, List<_Registered>>, Registration)> get _registries => [
    (_providers, Registration.provide),
    (_layers, Registration.intercept),
    (_wraps, Registration.wrap),
    (_listeners, Registration.on),
  ];

  /// 现在是哪个插件整个代替了 [pluginId]，没有是空。
  String? replacedBy(String pluginId) => _hidden[pluginId];

  /// 这一层看得见的全部插件：是什么状态、登记了哪些东西，照装的先后。
  List<PluginStatus> inspect() {
    final hidden = _hidden;
    return [
      for (final e in _visible)
        PluginStatus(
          e.plugin,
          state: switch (e) {
            _ when hidden.containsKey(e.plugin.id) => PluginState.replaced,
            _ when e.starting => PluginState.starting,
            _ when e.scope != null => PluginState.running,
            _ when e.failed => PluginState.failed,
            _ => PluginState.waiting,
          },
          replacedBy: hidden[e.plugin.id],
          registered: _registeredBy(e.plugin),
        ),
    ];
  }

  Map<Registration, Set<String>> _registeredBy(Plugin plugin) {
    final out = {for (final r in Registration.values) r: <String>{}};
    for (Kernel? k = this; k != null; k = k._parent) {
      for (final (kind, r) in k._registries) {
        for (final MapEntry(:key, :value) in kind.entries) {
          if (value.any((x) => identical(x.plugin, plugin))) out[r]!.add(key);
        }
      }
    }
    return out;
  }

  final _revisions = <String, int>{};

  /// 这个服务的提供、拦截每变一次加一。只读一个服务的地方以它判断要不要重读，别的插件
  /// 变了不受牵连。
  int revision(Service service) => _revisionOf(service.name);

  int _revisionOf(String name) => (_revisions[name] ?? 0) + (_parent?._revisionOf(name) ?? 0);

  final _announced = <String, int>{};

  /// 插件自己说 [service] 变了（[PluginScope.changed]）几次。装、撤插件不算。
  int announced(Service service) => (_announced[service.name] ?? 0) + (_parent?.announced(service) ?? 0);

  void _bump(String name) => _revisions[name] = (_revisions[name] ?? 0) + 1;

  /// 一个插件连续出错几次就停用。
  static const maxConsecutiveErrors = 3;

  final _providers = <String, List<_Provider>>{};
  final _layers = <String, List<_Layer>>{};
  final _listeners = <String, List<_Listener>>{};
  final _wraps = <String, List<_Wrap>>{};
  final _changeListeners = <void Function()>[];

  /// 包住 [point] 的插件，外层在前。
  List<(Plugin, Object)> wrappers(String point) => [
    for (final w in _live((k) => k._wraps, point)) (w.plugin, w.wrapper),
  ];

  /// 装、撤插件或插件说自己变了（[touch]）时通知，界面据此重建。
  void addChangeListener(void Function() fn) => _changeListeners.add(fn);

  void removeChangeListener(void Function() fn) => _changeListeners.remove(fn);

  /// 插件自己的设置变了，按会话缓存的东西、包过的界面都要重算。
  void touch() {
    _generation++;
    _notify();
  }

  void _notify() {
    for (final fn in [..._changeListeners]) {
      fn();
    }
  }

  /// 包装点等不走 [call] 的地方报告插件出错/正常，同样连续出错 3 次停用。
  /// [at] 是界面上的哪一处：各处各数各的，这一处好了不抵别处的错。
  void reportFailure(Plugin plugin, Object error, {String at = ''}) => _failed(plugin, error, at);

  void reportSuccess(Plugin plugin, {String at = ''}) => _succeeded(plugin, at);
  final _entries = <String, _Entry>{};

  /// 插件 → 哪一处 → 连着出了几次错。服务的调用合在一处（空字符串）。
  final _errors = <String, Map<String, int>>{};

  /// 最近的调用追踪，调试页用。
  final traces = <CallTrace>[];
  static const _keepTraces = 50;

  /// 插件被自动停用时告诉外面（设置页给一句话）。
  void Function(String pluginId, Object error)? onAutoDisabled;

  /// 插件每出一次错告诉外面（试跑时看原因用）。
  void Function(String pluginId, Object error)? onFailure;

  /// 这一层装着它，不管启动了没有。
  bool isInstalled(String pluginId) => _entries.containsKey(pluginId);

  bool isActive(String pluginId) => switch (_entryOf(pluginId)) {
    final e? => e.scope != null && !e.starting && !_hidden.containsKey(pluginId),
    null => false,
  };

  _Entry? _entryOf(String pluginId) => _entries[pluginId] ?? _parent?._entryOf(pluginId);

  /// 装上了，但它要的服务（[Plugin.needs]）还没人提供。
  bool isWaiting(String pluginId) => switch (_entries[pluginId]) {
    final e? => e.scope == null && !e.failed,
    null => _parent?.isWaiting(pluginId) ?? false,
  };

  /// 每装、撤一个插件加一。按会话缓存的东西（系统提示、工具）以它判断要不要重算。
  int get generation => _generation + (_parent?.generation ?? 0);
  var _generation = 0;

  Iterable<String> get active => [
    for (final id in _ids)
      if (isActive(id)) id,
  ];

  Iterable<String> get _ids => [...?_parent?._ids, ..._entries.keys];

  /// 装上插件。它要的服务还没人提供时先等着，有了再启动。[Plugin.setup] 是同步的插件，
  /// 这个调用一返回就生效，不用等 Future。
  Future<void> install(Plugin plugin) async {
    if (_entries.containsKey(plugin.id)) return;
    final entry = _entries[plugin.id] = _Entry(plugin);
    if (!_ready(plugin)) return;
    try {
      final started = _start(entry);
      if (started is Future<void>) await started;
    } on Object {
      if (identical(_entries[plugin.id], entry)) _entries.remove(plugin.id);
      rethrow;
    }
  }

  /// 只有它要代替的那个插件提供的不算：它一启动那个就看不见了。
  bool _ready(Plugin plugin) => plugin.needs.every(
    (s) => _live((k) => k._providers, s.name).any((p) => !plugin.replaces.contains(p.plugin.id)),
  );

  FutureOr<void> _start(_Entry entry) {
    final scope = PluginScope._(this, entry.plugin);
    for (final id in entry.plugin.replaces) {
      if (entry.plugin.trust == Trust.user && !entry.plugin.grants.replace.contains(id)) {
        entry.failed = true;
        throw PolicyError('${entry.plugin.id} 的清单里没有写要代替 $id');
      }
      final target = _visible.where((e) => e.plugin.id == id).firstOrNull?.plugin;
      if (target != null && entry.plugin.trust.index > target.replaceableBy.index) {
        entry.failed = true;
        throw PolicyError('${entry.plugin.id} 不能代替 $id');
      }
    }
    // 从开始启动起就代替，不等它启动完：界面上不会先闪一下原来的。
    _switch(() => entry.scope = scope);
    entry.starting = true;
    void failed() {
      _undo(scope);
      _switch(
        () => entry
          ..starting = false
          ..scope = null
          ..failed = true,
      );
      touch();
      _settle();
    }

    void done() {
      entry.starting = false;
      _errors.remove(entry.plugin.id);
      touch();
      _settle();
    }

    final FutureOr<void> setup;
    try {
      setup = entry.plugin.setup(scope);
    } on Object {
      failed();
      rethrow;
    }
    if (setup is! Future<void>) {
      done();
      return null;
    }
    final started = setup.then(
      (_) async {
        // 启动到一半被撤了：把它后来登记的也撤掉。
        if (identical(_entries[entry.plugin.id], entry) && identical(entry.scope, scope)) return done();
        _undo(scope);
        await entry.plugin.dispose();
        entry.starting = false;
        _settle();
      },
      onError: (Object e, StackTrace s) {
        if (identical(entry.scope, scope)) {
          failed();
        } else {
          _undo(scope);
          entry.starting = false;
        }
        Error.throwWithStackTrace(e, s);
      },
    );
    if (entry.plugin.trust == Trust.builtin) {
      final settled = started.then((_) {}, onError: (_) {});
      _starting.add(settled);
      unawaited(settled.whenComplete(() => _starting.remove(settled)));
    }
    return started;
  }

  static void _undo(PluginScope scope) {
    for (final undo in scope._undo.reversed) {
      undo();
    }
    scope._undo.clear();
  }

  /// 有人来、有人走以后，把等到了的启动、把等的人走了的停下，直到不再变。
  void _settle() {
    for (final entry in [..._entries.values]) {
      if (!identical(_entries[entry.plugin.id], entry)) continue;
      final ready = _ready(entry.plugin);
      if (entry.scope == null && ready && !entry.failed && !entry.starting) {
        try {
          final started = _start(entry);
          if (started is Future<void>) {
            unawaited(started.then((_) {}, onError: (Object e) => _startFailed(entry, e)));
          }
        } on Object catch (e) {
          _startFailed(entry, e);
        }
      } else if (entry.scope case final scope? when !ready) {
        _undo(scope);
        _switch(() => entry.scope = null);
        touch();
        // 还在启动的，等它启动完由 _start 释放。
        if (!entry.starting) unawaited(Future.sync(entry.plugin.dispose));
        _settle();
        return;
      }
    }
  }

  /// 等到了服务却没启动起来：不再试，告诉外面。
  void _startFailed(_Entry entry, Object error) => onAutoDisabled?.call(entry.plugin.id, error);

  Future<void> uninstall(String pluginId) async {
    final entry = _entries[pluginId];
    final scope = entry?.scope;
    _switch(() {
      _entries.remove(pluginId);
      entry?.scope = null;
    });
    if (entry == null || scope == null) return;
    _undo(scope);
    touch();
    _settle();
    // 还在启动的，等它启动完由 _start 释放。
    if (!entry.starting) await entry.plugin.dispose();
  }

  final _starting = <Future<void>>{};

  /// 等 App 自带的插件启动完（读自己的设置之类）。启动不起来的不等，用户装的不等。
  Future<void> ready() async {
    await _parent?.ready();
    while (_starting.isNotEmpty) {
      await Future.wait([..._starting]);
    }
  }

  /// 开关一个已知的插件：开着就装上，关着就撤掉。
  Future<void> setEnabled(Plugin plugin, bool enabled) => enabled ? install(plugin) : uninstall(plugin.id);

  void _failed(Plugin plugin, Object error, [String at = '']) {
    if (!_entries.containsKey(plugin.id)) {
      _parent?._failed(plugin, error, at);
      return;
    }
    onFailure?.call(plugin.id, error);
    final counts = _errors[plugin.id] ??= {};
    final n = counts[at] = (counts[at] ?? 0) + 1;
    if (n >= maxConsecutiveErrors && plugin.trust == Trust.user) {
      unawaited(uninstall(plugin.id));
      onAutoDisabled?.call(plugin.id, error);
    }
  }

  void _succeeded(Plugin plugin, [String at = '']) {
    if (!_entries.containsKey(plugin.id)) return _parent?._succeeded(plugin, at);
    _errors[plugin.id]?.remove(at);
  }

  /// 用户装的插件各自往 [method] 里给了什么，一处 provide 一份，不经过别人的 after。读不出来的是
  /// null，不计它出错。
  Map<String, List<List<T>>?> given<A, T>(ListMethod<A, T> method, A args) {
    final out = <String, List<List<T>>?>{};
    for (final p in _live((k) => k._providers, method.name)) {
      if (p.plugin.trust != Trust.user) continue;
      final id = p.plugin.id;
      if (out.containsKey(id) && out[id] == null) continue;
      try {
        out[id] = [...?out[id], (p.fn as dynamic)(args) as List<T>];
      } on Object {
        out[id] = null;
      }
    }
    return out;
  }

  /// 调一个服务方法：先按登记顺序一层层往里（先装的在最外层），最里面是最后提供的实现。
  /// 给了 [trace] 就把经过的每一层记在它上面。
  Future<R> call<A, R>(Method<A, R> method, A args, {CallTrace? trace}) => method._invoke(this, args, trace);

  Future<R> _run<A, R>(Method<A, R> method, A args, CallTrace? into) {
    final providers = _providersOf(method);
    final layers = _live((k) => k._layers, method.name);
    final trace = into ?? CallTrace(method.name);
    traces.add(trace);
    if (traces.length > _keepTraces) traces.removeAt(0);

    Future<R> provided(A a) async {
      for (var i = providers.length - 1; ; i--) {
        final p = providers[i];
        final sw = Stopwatch()..start();
        try {
          // 动态调用：call 的类型参数可能被推成更宽的（如 R?），不能按登记时的类型强转。
          final dynamic fn = p.fn;
          final r = p.plugin.trust == Trust.builtin
              ? await fn(a) as R
              : await _Budget(method.policy.timeout, timed: true).guard(Future.sync(() async => await fn(a) as R));
          trace.steps.add(TraceStep(p.plugin.id, sw.elapsedMicroseconds, 'provider'));
          if (p.plugin.trust == Trust.user) _succeeded(p.plugin);
          return r;
        } on Object catch (e) {
          if (p.plugin.trust == Trust.builtin) rethrow;
          trace.steps.add(TraceStep(p.plugin.id, sw.elapsedMicroseconds, 'error: $e'));
          _failed(p.plugin, e);
          if (i == 0 || method.policy.onProviderError == OnProviderError.stop) rethrow;
        }
      }
    }

    Future<R> run(int i, A a) async {
      if (i == layers.length) {
        return provided(a);
      }
      final layer = layers[i];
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

  List<_Provider> _providersOf(Service service) {
    final providers = _live((k) => k._providers, service.name);
    if (providers.isEmpty) throw StateError('没有插件提供 ${service.name}');
    return providers;
  }

  /// 调一个当场交结果的服务。列表没人往里加时是空的。
  R get<A, R>(SyncMethod<A, R> method, A args) => method._invoke(this, args);

  R _provideSync<A, R>(SyncMethod<A, R> method, A args) {
    final providers = _providersOf(method);
    for (var i = providers.length - 1; ; i--) {
      final p = providers[i];
      try {
        final r = (p.fn as dynamic)(args) as R;
        if (p.plugin.trust == Trust.user) _succeeded(p.plugin);
        return r;
      } on Object catch (e) {
        if (p.plugin.trust == Trust.builtin) rethrow;
        _failed(p.plugin, e);
        if (i == 0 || method.policy.onProviderError == OnProviderError.stop) rethrow;
      }
    }
  }

  List<T> _merge<A, T>(ListMethod<A, T> method, A args) {
    // sort 不保证同 order 的先后，带上装的次序。
    final providers = _live((k) => k._providers, method.name).indexed.toList()
      ..sort((a, b) => a.$2.order != b.$2.order ? a.$2.order.compareTo(b.$2.order) : a.$1.compareTo(b.$1));
    final seen = <String>{};
    final out = <T>[];
    for (final (_, p) in providers) {
      try {
        // 先读完再收：读到一半出错的，一项都不要。
        final items = [for (final item in (p.fn as dynamic)(args) as List<T>) (method.id(item), item)];
        Object? clash;
        for (final (id, item) in items) {
          if (seen.add(id)) {
            out.add(item);
          } else {
            clash = StateError('${method.name} 里已经有一项叫 $id');
          }
        }
        if (clash != null) {
          if (p.plugin.trust == Trust.builtin) throw clash;
          _failed(p.plugin, clash);
        } else if (p.plugin.trust == Trust.user) {
          _succeeded(p.plugin);
        }
      } on Object catch (e) {
        if (p.plugin.trust == Trust.builtin) rethrow;
        _failed(p.plugin, e);
      }
    }
    return out;
  }

  R _runSync<A, R>(SyncMethod<A, R> method, A args) {
    final layers = _live((k) => k._layers, method.name);
    R run(int i, A a) {
      if (i == layers.length) return method._provided(this, a);
      final layer = layers[i];
      var called = false;
      Object? innerError;
      late R inner;
      R next(A nextArgs) {
        if (called) return innerError != null ? throw innerError! : inner;
        called = true;
        try {
          return inner = run(i + 1, layer.mode == InterceptMode.full ? nextArgs : a);
        } on Object catch (e) {
          innerError = e;
          rethrow;
        }
      }

      final R r;
      try {
        r = (layer.fn as dynamic)(a, next) as R;
      } on Object catch (e) {
        // 里面一层出的错原样往外抛，不算这个插件的错。
        if (innerError != null) rethrow;
        if (e is Blocked) {
          if (layer.mode == InterceptMode.observe) return next(a);
          rethrow;
        }
        _failed(layer.plugin, e);
        return next(a);
      }
      _succeeded(layer.plugin);
      return layer.mode == InterceptMode.full ? r : next(a);
    }

    return run(0, args);
  }

  /// 调一个边算边交的服务。
  Stream<T> stream<A, T>(StreamMethod<A, T> method, A args) => method._invoke(this, args);

  Stream<T> _runStream<A, T>(StreamMethod<A, T> method, A args) {
    final provider = _providersOf(method).last;
    final layers = _live((k) => k._layers, method.name);
    Stream<T> run(int i, A a) => i == layers.length
        ? (provider.fn as dynamic)(a) as Stream<T>
        : _streamLayer<A, T>(layers[i], a, (a) => run(i + 1, a));
    return run(0, args);
  }

  Stream<T> _streamLayer<A, T>(_Layer layer, A args, Stream<T> Function(A args) inner) async* {
    StreamIterator<T>? source;
    // 里面那次还没走完：不能再开一次；这一层停下时要替它关。
    var open = false;
    // 里面交来、这一层拿了还没交出东西的，出错时从这里接上。
    final held = Queue<T>();
    Object? innerError;
    Stream<T> next(A a) async* {
      if (open) throw StateError('上一次 next 还没走完');
      open = true;
      innerError = null;
      final it = source = StreamIterator(inner(a));
      while (true) {
        try {
          if (!await it.moveNext()) {
            open = false;
            return;
          }
        } on Object catch (e) {
          innerError = e;
          open = false;
          rethrow;
        }
        held.add(it.current);
        yield it.current;
      }
    }

    try {
      try {
        await for (final item in (layer.fn as dynamic)(args, next) as Stream<T>) {
          held.clear();
          yield item;
        }
        _succeeded(layer.plugin);
        return;
      } on Object catch (e) {
        if (innerError != null || e is Blocked) rethrow;
        _failed(layer.plugin, e);
      }
      final it = source ??= StreamIterator(inner(args));
      open = true;
      while (held.isNotEmpty) {
        yield held.removeFirst();
      }
      while (await it.moveNext()) {
        yield it.current;
      }
      open = false;
    } finally {
      if (open) await source?.cancel();
    }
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
    final list = _live((k) => k._listeners, event.name);
    await Future.wait([
      for (final l in list)
        Future.sync(() async => await (l.fn as dynamic)(value))
            .then((_) => _succeeded(l.plugin))
            .catchError((Object e) => _failed(l.plugin, e)),
    ]);
  }
}

/// 一层拦截的时限：往里走时暂停计时，里面回来后接着计。
///
/// 不给每次调用建计时器：所有在途的时限挂在一个每 20 ms 看一眼的看门狗上，没有在途的就停。
/// 时限是秒级的，差 20 ms 无所谓；省下的是每次调用建、取消计时器的几十微秒。
class _Budget {
  _Budget(this.limit, {required this.timed}) {
    _sw.start();
  }

  final bool timed;
  final Duration limit;
  final _sw = Stopwatch();
  Completer<Object?>? _waiting;

  static final _live = <_Budget>{};
  static Timer? _watchdog;

  int get spentMicros => _sw.elapsedMicroseconds;

  void pause() => _sw.stop();

  void resume() {
    if (_waiting != null) _sw.start();
  }

  static void _tick(Timer _) {
    for (final b in [..._live]) {
      if (b._sw.elapsed >= b.limit) {
        _live.remove(b);
        final w = b._waiting;
        if (w != null && !w.isCompleted) w.completeError(TimeoutException('拦截超时', b.limit));
      }
    }
    if (_live.isEmpty) {
      _watchdog?.cancel();
      _watchdog = null;
    }
  }

  Future<T> guard<T>(Future<T> work) async {
    if (!timed) return work;
    final w = _waiting = Completer<Object?>();
    _live.add(this);
    _watchdog ??= Timer.periodic(const Duration(milliseconds: 20), _tick);
    unawaited(
      work.then(
        (v) {
          if (!w.isCompleted) w.complete(v);
        },
        onError: (Object e, StackTrace s) {
          if (!w.isCompleted) w.completeError(e, s);
        },
      ),
    );
    try {
      return await w.future as T;
    } finally {
      _live.remove(this);
      _sw.stop();
    }
  }
}
