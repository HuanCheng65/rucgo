/// 装在 App 里的迷你应用：清单、打开方式。
///
/// 用户做的应用装在支持目录里（见 user_apps.dart）；内置的名单目前为空，要内置时编译进 assets/miniapp/apps/。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/components.dart';
import '../design/page.dart';
import '../state/capabilities.dart';
import 'app_view.dart';
import 'builder/build_screen.dart';
import 'builder/user_app_menu.dart';
import 'hosts.dart';
import 'render.dart' show MediaFiles;
import 'user_apps.dart';

class MiniAppManifest {
  const MiniAppManifest({
    required this.id,
    required this.name,
    required this.icon,
    IconData? activeIcon,
    required this.scopes,
    this.every,
    this.events = const {},
    this.iconName,
    this.description,
    this.bundlePath,
    this.manifestPath,
    this.project,
    this.version,
    this.changesApp = false,
    this.changesOff = false,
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

  /// 应用用 on() 等着的事件（编译出的清单里的 events），如 `card.trade`。有新的就叫醒它。
  final Set<String> events;

  /// 用户做的应用：app.json 里的图标名、一句话介绍。
  final String? iconName;
  final String? description;

  /// 用户做的应用：装上的那一版编译好的代码与清单（见 user_apps.dart）。内置的为空。
  final String? bundlePath;
  final String? manifestPath;

  /// 用户做的应用：写它的项目目录名与装上的是第几版。
  final String? project;
  final int? version;

  /// 这个应用改动 App（清单里有 wraps / hooks，见 lib/plugins/miniapp_plugin.dart）。
  final bool changesApp;

  /// 用户在应用菜单里停用了它对 App 的改动（应用本身照常用）。
  final bool changesOff;

  bool get userMade => bundlePath != null;

  String get caller => 'app:$id';
  String get bundleAsset => 'assets/miniapp/apps/$id.js';
}

/// 内置的迷你应用：没有（2026-12-12 Echo 定，应用都由用户自己做）。取快递、研讨间两个示例在
/// miniapps/examples/，只给测试用。名单留着，以后要内置时往这里加。
const builtinMiniApps = <MiniAppManifest>[];

MiniAppManifest? miniAppByCaller(String caller) => allMiniApps.where((a) => a.caller == caller).firstOrNull;

/// 运行时与应用编译好的代码。
Future<(String, String)> loadMiniAppCode(MiniAppManifest app) async => (
  await rootBundle.loadString('assets/miniapp/runtime.js'),
  switch (app.bundlePath) {
    final path? => await File(path).readAsString(),
    null => await rootBundle.loadString(app.bundleAsset),
  },
);

/// 打开一个迷你应用。[action] 是通知按钮的编号。这个应用已经开着时回到它那一页、把按钮
/// 交给它，不再开第二份（两份同时改一个存储会互相覆盖）。
Future<void> openMiniApp(BuildContext context, MiniAppManifest app, {String? action}) async {
  // 放在底栏上的应用：切到那一格。
  if (openTabbedMiniApp?.call(app, action) ?? false) return;
  final nav = Navigator.of(context);
  if (_live[app.id] case final route? when route.isActive) {
    nav.popUntil((r) => r == route);
    if (action != null) MiniAppHosts.deliver(app.id, action);
    return;
  }
  await nav.push(
    MaterialPageRoute<void>(
      builder: (_) => MiniAppScreen(app: app, action: action),
    ),
  );
}

/// 外壳登记：应用放在底栏上时由外壳切过去，返回 true。
bool Function(MiniAppManifest app, String? action)? openTabbedMiniApp;

/// 切到底栏上那一格时应用还没建起来：按钮编号先放这里，建的时候带上。
final pendingMiniAppActions = <String, String>{};

/// 开着界面的应用：它在哪一页。
final _live = <String, Route<Object?>>{};

/// 在前台不出界面地跑着的应用（见 background.dart）。这时打开它要等那一遍跑完，免得两份
/// 同时写存储。
final runningInBackground = <String, Future<void>>{};

/// 这个应用开着界面时把按钮编号（null 是叫醒）交给它，返回 true；没开着返回 false。
bool deliverToOpenMiniApp(MiniAppManifest app, String? action) =>
    (_live[app.id]?.isActive ?? false) && MiniAppHosts.deliver(app.id, action);

class MiniAppScreen extends ConsumerStatefulWidget {
  const MiniAppScreen({super.key, required this.app, this.action});

  final MiniAppManifest app;
  final String? action;

  @override
  ConsumerState<MiniAppScreen> createState() => _MiniAppScreenState();
}

class _MiniAppScreenState extends ConsumerState<MiniAppScreen> {
  late MiniAppManifest _app = widget.app;
  late MiniAppLease _lease = _open();
  Route<Object?>? _route;

  MiniAppLease _open() =>
      MiniAppHosts.open(_app, ref.read(capabilityRegistryProvider), () => mounted ? context : null);

  @override
  void initState() {
    super.initState();
    UserApps.changes.addListener(_installedChanged);
    if (widget.action case final action?) MiniAppHosts.deliver(_app.id, action);
  }

  /// 用户做的应用更新了（制作页里点了「更新」、恢复了旧版本）：换上新的那版。
  void _installedChanged() {
    if (!_app.userMade) return;
    final now = UserApps.byId(_app.id);
    if (now == null) return;
    if (now.version == _app.version) {
      // 只是开关了对 App 的改动：菜单跟着变，代码不用重载。
      if (now.changesOff != _app.changesOff) setState(() => _app = now);
      return;
    }
    final old = _lease;
    setState(() {
      _app = now;
      _lease = _open();
    });
    old.release();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _route) _live[widget.app.id] = _route = route;
  }

  @override
  void dispose() {
    UserApps.changes.removeListener(_installedChanged);
    if (_live[widget.app.id] == _route) _live.remove(widget.app.id);
    _lease.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    final menu = [if (app.userMade) UserAppMenu(app: app)];
    return FutureBuilder(
      key: ValueKey(_lease),
      future: _lease.host,
      builder: (context, snap) => switch (snap.data) {
        final host? => MiniAppView.shared(
          title: app.name,
          host: host,
          menu: menu,
          media: miniAppMediaFiles(app),
          onFix: switch (app.project) {
            final project? => (error) => unawaited(
              BuildScreen.open(context, ref, project, request: '应用运行时出错：\n$error\n\n请找出原因并修复。'),
            ),
            null => null,
          },
        ),
        null => Scaffold(
          body: RucPage(title: app.name, actions: menu, children: [RucMessage.loading()]),
        ),
      },
    );
  }
}

/// 应用选过的图在哪（见 [MiniRenderer.media]）。
MediaFiles miniAppMediaFiles(MiniAppManifest app) =>
    (now: (id) => miniAppMedia.fileNow(app.caller, id), find: (id) => miniAppMedia.file(app.caller, id));
