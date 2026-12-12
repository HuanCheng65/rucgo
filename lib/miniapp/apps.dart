/// 装在 App 里的迷你应用：清单、打开方式。
///
/// 第一期只有内置的（打包在 assets/miniapp/apps/ 下，用 JSX 写、编译成一个 JS 文件）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities/capability.dart';
import '../design/components.dart';
import '../design/dialogs.dart';
import '../state/capabilities.dart';
import 'app_view.dart';

class MiniAppManifest {
  const MiniAppManifest({
    required this.id,
    required this.name,
    required this.icon,
    IconData? activeIcon,
    required this.scopes,
    this.every,
  }) : _activeIcon = activeIcon; // ignore: prefer_initializing_formals

  /// 如 `parcels`。能力层里的调用方编号是 `app:parcels`。
  final String id;
  final String name;
  final IconData icon;

  /// 放在底栏上选中时的图标（实心的那个）。
  IconData get activeIcon => _activeIcon ?? icon;
  final IconData? _activeIcon;

  /// 用到的权限范围。内置应用随 App 一起审过，直接算用户同意。
  final Set<String> scopes;

  /// 应用用 every() 要定时跑时，最短的间隔（编译出的清单里的 every）。后台按它叫醒。
  final Duration? every;

  String get caller => 'app:$id';
  String get bundleAsset => 'assets/miniapp/apps/$id.js';
}

/// 取快递：读取件短信，取件码放在通知栏，快到期时提醒。源码在 miniapps/parcels/。
const parcelsApp = MiniAppManifest(
  id: 'parcels',
  name: '取快递',
  icon: Icons.inventory_2_outlined,
  activeIcon: Icons.inventory_2,
  scopes: {'store', 'notify', 'sms:read', 'clipboard', 'tile'},
);

/// 研讨间：盯成长空间某个时段，空出来就通知，点通知确认就约。源码在 miniapps/studyrooms/。
const studyRoomsApp = MiniAppManifest(
  id: 'studyrooms',
  name: '研讨间',
  icon: Icons.meeting_room_outlined,
  activeIcon: Icons.meeting_room,
  scopes: {'store', 'notify', 'tile', 'spaces:read', 'spaces:book'},
  every: Duration(minutes: 15),
);

/// 内置的迷你应用。
const builtinMiniApps = [parcelsApp, studyRoomsApp];

MiniAppManifest? miniAppByCaller(String caller) =>
    builtinMiniApps.where((a) => a.caller == caller).firstOrNull;

/// 运行时与应用编译好的代码。
Future<(String, String)> loadMiniAppCode(MiniAppManifest app) async =>
    (await rootBundle.loadString('assets/miniapp/runtime.js'), await rootBundle.loadString(app.bundleAsset));

/// 打开一个迷你应用。[action] 是通知按钮的编号。这个应用已经开着时回到它那一页、把按钮
/// 交给它，不再开第二份（两份同时改一个存储会互相覆盖）。
Future<void> openMiniApp(BuildContext context, MiniAppManifest app, {String? action}) async {
  // 放在底栏上的应用：切到那一格。
  if (openTabbedMiniApp?.call(app, action) ?? false) return;
  final nav = Navigator.of(context);
  if (_live[app.id] case (final route, final actions)) {
    if (route.isActive) {
      nav.popUntil((r) => r == route);
      if (action != null) actions.add(action);
      return;
    }
  }
  await nav.push(MaterialPageRoute<void>(builder: (_) => MiniAppScreen(app: app, action: action)));
}

/// 外壳登记：应用放在底栏上时由外壳切过去，返回 true。
bool Function(MiniAppManifest app, String? action)? openTabbedMiniApp;

/// 切到底栏上那一格时应用还没建起来：按钮编号先放这里，建的时候带上。
final pendingMiniAppActions = <String, String>{};

/// 开着的应用：它的页面和交按钮的口子。
final _live = <String, (Route<Object?>, StreamController<String?>)>{};

/// 在前台不出界面地跑着的应用（见 background.dart）。这时打开它要等那一遍跑完，免得两份
/// 同时写存储。
final runningInBackground = <String, Future<void>>{};

/// 这个应用开着界面时把按钮编号（null 是叫醒）交给它，返回 true；没开着返回 false。
bool deliverToOpenMiniApp(MiniAppManifest app, String? action) {
  final live = _live[app.id];
  if (live == null || !live.$1.isActive) return false;
  live.$2.add(action);
  return true;
}

class _Caller implements CapabilityCaller {
  _Caller(this.app, this.context);

  final MiniAppManifest app;
  final BuildContext Function() context;

  @override
  String get id => app.caller;

  @override
  String get name => app.name;

  @override
  Set<String> get scopes => app.scopes;

  @override
  Future<bool> confirm(Capability capability, String summary) async {
    final c = context();
    if (!c.mounted) return false;
    return showRucConfirm(c, title: app.name, body: summary, confirm: capability.verb, dismiss: '取消');
  }
}

class MiniAppScreen extends ConsumerStatefulWidget {
  const MiniAppScreen({super.key, required this.app, this.action});

  final MiniAppManifest app;
  final String? action;

  @override
  ConsumerState<MiniAppScreen> createState() => _MiniAppScreenState();
}

class _MiniAppScreenState extends ConsumerState<MiniAppScreen> {
  late final _code = _load(widget.app.bundleAsset);
  final _actions = StreamController<String?>.broadcast();
  Route<Object?>? _route;

  Future<(String, String)> _load(String bundle) async {
    await runningInBackground[widget.app.id];
    return loadMiniAppCode(widget.app);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _route) {
      _route = route;
      _live[widget.app.id] = (route, _actions);
    }
  }

  @override
  void dispose() {
    if (_live[widget.app.id]?.$2 == _actions) _live.remove(widget.app.id);
    unawaited(_actions.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final registry = ref.watch(capabilityRegistryProvider);
    final caller = _Caller(widget.app, () => context);
    return FutureBuilder(
      future: _code,
      builder: (context, snap) => switch (snap.data) {
        (final runtime, final bundle) => MiniAppView(
            title: widget.app.name,
            runtime: runtime,
            bundle: bundle,
            capabilities: (name, args) => registry.call(name, args, caller),
            action: widget.action,
            actions: _actions.stream,
          ),
        null => Scaffold(body: RucMessage.loading()),
      },
    );
  }
}
