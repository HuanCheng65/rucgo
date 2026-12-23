/// 界面 isolate 里开着的迷你应用：一个应用只开一份，几处一起用。
///
/// 用它的有：应用自己的界面（[MiniAppScreen]）、它接管的 App 页面（plugins/miniapp_page.dart）、
/// 改学校数据和 Remi 提示的 after / before（没有界面，一直留着，见 [start]）。各处画各处的，数据是
/// 同一份，不会两边同时写存储。都不用了就关。
///
/// 后台 isolate 有自己的一份名册，只用 [start] 那种。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../capabilities/capability.dart';
import '../capabilities/permissions.dart';
import '../capabilities/registry.dart';
import '../design/dialogs.dart';
import 'apps.dart';
import 'engine.dart';
import 'exports.dart' show loadMiniAppManifest;
import 'pages.dart';
import 'permission_dialog.dart';
import 'permissions.dart';

/// 一处界面占着一个开着的应用。不画了要 [release]。
class MiniAppLease {
  MiniAppLease._(this._entry, this.context);

  final _Entry _entry;

  /// 这处界面的 context；已经拿下来的为空。
  final BuildContext? Function() context;

  /// 起好的应用。代码读不出来时抛出；应用自己的错看 [MiniAppHost.error]。
  Future<MiniAppHost> get host => _entry.host;

  var _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _entry.leases.remove(this);
    if (_entry.leases.isEmpty) _entry.gate.left();
    _entry.closeIfUnused();
  }

  /// 用户没有允许、因此没给应用的权限。允许了就去掉。
  ValueListenable<List<PermissionNeed>> get refused => _entry.refused;

  /// 用户在 App 加的横幅上点了「允许」。
  Future<void> allow(PermissionNeed need) => _entry.gate.ask(need);

  /// 旧应用不会自己请求通知授权：会在后台发通知的，第一次打开时由 App 问；等它先问完别的。
  Future<void> askToNotify() async {
    final app = _entry.app;
    if (app.api >= 2) return;
    const notify = PermissionNeed(AppPermission.notify);
    if (AppPermissions.grant(app.caller, notify.key) != null) return;
    if (undeclaredPermission(app, AppPermission.notify)) return;
    final host = await _entry.host;
    final manifest = await loadMiniAppManifest(app);
    if (manifest == null || !notifiesInBackground(manifest)) return;
    await host.whenIdle(timeout: const Duration(minutes: 2));
    if (!_released && AppPermissions.grant(app.caller, notify.key) == null) await _entry.gate.ask(notify);
  }

  /// 用户正看着这处界面（或它压上去的页）。
  Route<Object?>? get _shown {
    final c = context();
    if (c == null || !c.mounted) return null;
    final route = ModalRoute.of(c);
    return route != null && MiniPages.showing(route) && _onThisTab(c, route) ? route : null;
  }

  /// 底栏上没在看的那一格不算。只看 [route] 里面的 TickerMode：应用自己的下一页盖上来时，整个 [route] 也会停表，
  /// 那时用户仍在用它。
  static bool _onThisTab(BuildContext context, ModalRoute<Object?> route) {
    final top = route.subtreeContext;
    // 点了 App 页面里的按钮的，认的就是整页。
    if (context == top) return true;
    var on = true;
    context.visitAncestorElements((e) {
      if (e == top) return false;
      if (e.widget case TickerMode(enabled: false)) on = false;
      return on;
    });
    return on;
  }
}

class _Entry {
  _Entry(this.app, this.registry) {
    host = _start()..ignore();
    AppPermissions.changes.addListener(_permissionsChanged);
  }

  late final gate = PermissionGate(
    app,
    prompt: showPermissionDialog,
    screen: () => shown?.navigator?.context ?? (hooking ? MiniAppHosts.rootContext?.call() : null),
    inUse: () => _resumed && (shown != null || kept),
    tapped: () => ready?.justTapped ?? false,
    manifest: () => loadMiniAppManifest(app),
    onRefused: (need) {
      if (refused.value.any((n) => n.key == need.key)) return;
      // 可能正在画这一帧。
      scheduleMicrotask(() => refused.value = [...refused.value, need]);
    },
  );
  final refused = ValueNotifier<List<PermissionNeed>>(const []);

  /// App 正停在用户办的一件事上等它检查（before）：这时可以在 App 的界面上问权限。
  bool get hooking => MiniAppHosts.hooking(app.caller);

  static bool get _resumed => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    _ => false,
  };

  /// 用户改了选择：允许了的从 [refused] 去掉，叫应用再看一眼（短信、事件从头补读）。
  void _permissionsChanged() {
    final now = AppPermissions.grantsOf(app.caller);
    if (mapEquals(now, _grants)) return;
    _grants = now;
    refused.value = [
      for (final n in refused.value) if (gate.status(n).status != 'granted') n,
    ];
    ready?.wake();
  }

  late var _grants = AppPermissions.grantsOf(app.caller);

  final MiniAppManifest app;
  CapabilityRegistry registry;
  late final Future<MiniAppHost> host;

  /// 起好了的那份（查有没有出错用）。
  MiniAppHost? ready;
  final leases = <MiniAppLease>[];

  /// 没有界面也留着。
  var kept = false;
  var _closed = false;

  Future<MiniAppHost> _start() async {
    // 正在不出界面地跑一遍：等它跑完，免得两份同时写存储。
    await runningInBackground[app.id];
    final (String, String) code;
    try {
      code = await loadMiniAppCode(app);
    } on Object {
      // 代码读不出来：这份作废，下次再要用时重读。
      if (identical(MiniAppHosts._open[app.id], this)) MiniAppHosts._open.remove(app.id);
      rethrow;
    }
    final (runtime, bundle) = code;
    final caller = _Caller(this);
    final h = await MiniAppHost.start(
      runtime: runtime,
      bundle: bundle,
      capabilities: (name, args) => registry.call(name, args, caller),
      onLog: (level, text) => debugPrint('[${app.id}] $level: $text'),
      mount: false,
    );
    if (_closed) h.dispose();
    return ready = h;
  }

  void closeIfUnused() {
    if (kept || leases.isNotEmpty || _closed) return;
    _closed = true;
    if (identical(MiniAppHosts._open[app.id], this)) MiniAppHosts._open.remove(app.id);
    AppPermissions.changes.removeListener(_permissionsChanged);
    ready?.dispose();
  }

  Route<Object?>? get shown {
    for (final l in leases.reversed) {
      if (l._shown case final route?) return route;
    }
    return null;
  }
}

abstract final class MiniAppHosts {
  static final _open = <String, _Entry>{};

  /// 最外层的界面，由外壳设上。
  static BuildContext? Function()? rootContext;

  static final _hooking = <String, int>{};

  /// 应用 [caller] 正在检查用户要办的一件事。
  static bool hooking(String caller) => (_hooking[caller] ?? 0) > 0;

  static Future<T> whileHooking<T>(String caller, Future<T> Function() body) async {
    _hooking[caller] = (_hooking[caller] ?? 0) + 1;
    try {
      return await body();
    } finally {
      _hooking[caller] = _hooking[caller]! - 1;
    }
  }

  /// 应用 [caller] 有权限弹窗等着用户选：等它的先不算超时。
  static bool asking(String caller) => _open.values.any((e) => e.app.caller == caller && e.gate.asking);

  static _Entry _entry(MiniAppManifest app, CapabilityRegistry registry) {
    final now = _open[app.id];
    if (now != null) {
      final same = now.app.version == app.version && now.app.bundlePath == app.bundlePath;
      if (same && now.ready?.error == null) return now..registry = registry;
      // 换了版本，或者出错停了：另起一份。旧的等还在画它的地方都换走再关。
      stop(app.id);
    }
    return _open[app.id] = _Entry(app, registry);
  }

  /// 一处界面要用 [app]：开着就用开着的，没开就起。
  static MiniAppLease open(MiniAppManifest app, CapabilityRegistry registry, BuildContext? Function() context) {
    final entry = _entry(app, registry);
    final lease = MiniAppLease._(entry, context);
    entry.leases.add(lease);
    return lease;
  }

  /// 起好 [app] 并一直留着，直到 [stop]：after / before 每次 Remi 提问都要跑，接管的页面点开就要
  /// 显示，每次冷启动太慢。
  static Future<MiniAppHost> start(MiniAppManifest app, CapabilityRegistry registry) =>
      (_entry(app, registry)..kept = true).host;

  /// 把按钮编号交给应用，没开就起一份留着。应用出错停了就抛出。
  static Future<void> send(MiniAppManifest app, String action, CapabilityRegistry Function() registry) async {
    final host = await start(app, registry());
    if (host.error case final String error) {
      stop(app.id);
      throw StateError(error);
    }
    host.action(action);
  }

  /// 开着就把按钮编号（null 是叫醒）交给它，返回 true。
  static bool deliver(String id, String? action) {
    final entry = _open[id];
    if (entry == null || entry.ready?.error != null) return false;
    entry.host.then((h) => action == null ? h.wake() : h.action(action), onError: (_) {});
    return true;
  }

  /// 用户正看着应用 [id] 画的哪一处：它所在的页面。没在看为空。
  static Route<Object?>? shownRoute(String id) => _open[id]?.shown;

  /// 不再留着 [id]。还有界面在画它的，等界面放开再关；之后再要用的是新的一份。
  static void stop(String id) => _open.remove(id)
    ?..kept = false
    ..closeIfUnused();

  static void stopAll() => [..._open.keys].forEach(stop);
}

/// 办能力时的身份。要用户确认的，在用户正看着的那处界面上问；没有界面在看就不办。
class _Caller implements PermissionHolder {
  _Caller(this._entry);

  final _Entry _entry;

  MiniAppManifest get app => _entry.app;

  @override
  String get id => app.caller;

  @override
  String get name => app.name;

  @override
  Set<String> get scopes => app.scopes;

  @override
  Future<bool> permit(PermissionNeed need) => _entry.gate.permit(need);

  @override
  Future<PermissionStatus> status(PermissionNeed need) async => _entry.gate.status(need);

  @override
  Future<PermissionStatus> request(PermissionNeed need) => _entry.gate.request(need);

  @override
  bool get visible => _entry.gate.inUse();

  @override
  bool get justTapped => _entry.ready?.justTapped ?? false;

  @override
  Set<String> get closedMailboxes => AppPermissions.closedMailboxes(app.caller);

  @override
  Future<bool> confirm(Capability capability, String summary) async {
    final c = _entry.shown?.navigator?.context;
    if (c == null || !c.mounted) return false;
    return showRucConfirm(
      c,
      title: app.name,
      body: summary,
      confirm: capability.verb,
      dismiss: capability.verb.startsWith('取消') ? '暂不取消' : '取消',
      destructive: capability.destructive,
      scrollable: true,
    );
  }
}
