/// 装在 App 里的迷你应用：清单、打开方式。
///
/// 用户做的应用装在支持目录里（见 user_apps.dart）；内置的名单目前为空，要内置时编译进 assets/miniapp/apps/。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/skills.dart';
import '../capabilities/permissions.dart';
import '../design/components.dart';
import '../design/page.dart';
import '../plugins/switches.dart';
import '../state/capabilities.dart';
import 'app_view.dart';
import 'builder/build_screen.dart';
import 'builder/user_app_menu.dart';
import 'engine.dart' show settingsSurface;
import 'hosts.dart';
import 'manage/app_page.dart';
import 'manage/manage_parts.dart' show pushManage;
import 'permission_banner.dart';
import 'permissions.dart';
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
    this.replaces = const {},
    this.api = 1,
    this.purposes = const {},
  }) : _activeIcon = activeIcon; // ignore: prefer_initializing_formals

  /// 如 `parcels`。能力层里的调用方编号是 `app:parcels`。
  final String id;
  final String name;
  final IconData icon;

  /// 放在底栏上选中时的图标（实心的那个）。
  IconData get activeIcon => _activeIcon ?? icon;
  final IconData? _activeIcon;

  /// 声明了什么（见 [DeclaredPermissions.granted]）。用户允许了没有另存在 permissions.dart。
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

  /// 这个应用改动 App（见 [manifestChangesApp]）。
  final bool changesApp;

  /// 整个代替哪几项自带的（`replace()`）。占着服务页图标、磁贴位置的，第一帧就要换好，来不及读清单，所以记在名册里。
  final Set<String> replaces;

  /// 照哪一版接口写的（app.json 的 api），见 capabilities/permissions.dart 的 [miniAppApi]。
  final int api;

  /// app.json 的 permissions：每项权限拿来做什么。
  final Map<AppPermission, PermissionPurpose> purposes;

  bool get userMade => bundlePath != null;

  String get caller => 'app:$id';
  String get bundleAsset => 'assets/miniapp/apps/$id.js';
}

/// 清单里有给 Remi 的常驻动作（`action({ always: true })`）。
bool hasAlwaysActions(Map<String, Object?> manifest) => switch (manifest['exports']) {
  final Map<Object?, Object?> exports => exports.values.any((e) => e is Map && e['kind'] == 'action' && e['always'] == true),
  _ => false,
};

/// 清单里在 Remi 回答中画的卡片（view、action 的 card）：接口名对包装点。
Map<String, String> remiCardsOf(Map<String, Object?> manifest) => switch (manifest['exports']) {
  final Map<Object?, Object?> exports => {
    for (final MapEntry(:key, :value) in exports.entries)
      if (value case {'card': final String point}) '$key': point,
  },
  _ => const {},
};

/// 清单里给 Remi 的做法说明（`skill()`）。
List<Skill> skillsOf(Map<String, Object?> manifest) => [
  for (final s in manifest['skills'] as List<Object?>? ?? const [])
    if (s case {'name': final String name, 'description': final String description, 'body': final String body})
      Skill(name: name, description: description, body: body),
];

/// 清单里有改动 App 的：wrap、after / before / provide、replace，或给 Remi 的常驻动作、卡片、做法说明。装进插件内核的是
/// 这些应用（lib/plugins/miniapp_plugin.dart）。
bool manifestChangesApp(Map<String, Object?> manifest) =>
    [for (final key in const ['wraps', 'hooks', 'replaces', 'skills']) ...?(manifest[key] as List<Object?>?)?.nonNulls].isNotEmpty ||
    hasAlwaysActions(manifest) ||
    remiCardsOf(manifest).isNotEmpty;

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
  // 停用了的打不开：去管理页，那里能启用、能看见为什么停。
  if (!PluginSwitches.isOn(app.caller)) {
    pushManage(context, MiniAppManagePage(id: app.id));
    return;
  }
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

/// 清单里有设置页（`settings()`）。
bool hasSettings(Map<String, Object?>? manifest) => manifest?['settings'] == true;

/// 清单里写明没有自己的首页，打开就是设置页。
bool opensToSettings(Map<String, Object?>? manifest) => manifest?['home'] == false;

/// 打开一个迷你应用的设置页。应用自己的页面不用开着；开着的话两边是同一份数据。
Future<void> openMiniAppSettings(BuildContext context, MiniAppManifest app) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _RunningApp(app: app, settings: true)));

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

/// 应用的界面。停用了就停下它，只留一句话（放在底栏上的、开着时在别处停用的）。
class MiniAppScreen extends StatelessWidget {
  const MiniAppScreen({super.key, required this.app, this.action});

  final MiniAppManifest app;
  final String? action;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: PluginSwitches.changes,
    builder: (context, _) => PluginSwitches.isOn(app.caller)
        ? _RunningApp(app: app, action: action)
        : Scaffold(
            body: RucPage(
              title: app.name,
              children: [
                RucMessage(
                  text: '已停用',
                  actionLabel: '管理',
                  onAction: () => pushManage(context, MiniAppManagePage(id: app.id)),
                ),
              ],
            ),
          ),
  );
}

class _RunningApp extends ConsumerStatefulWidget {
  const _RunningApp({required this.app, this.action, this.settings = false});

  final MiniAppManifest app;
  final String? action;

  /// 画的是它的设置页，不是首页。
  final bool settings;

  @override
  ConsumerState<_RunningApp> createState() => _RunningAppState();
}

class _RunningAppState extends ConsumerState<_RunningApp> {
  late MiniAppManifest _app = widget.app;
  late MiniAppLease _lease = _open();
  Route<Object?>? _route;

  MiniAppLease _open() =>
      MiniAppHosts.open(_app, ref.read(capabilityRegistryProvider), () => mounted ? context : null);

  @override
  void initState() {
    super.initState();
    UserApps.changes.addListener(_installedChanged);
    AppPermissions.touch(_app.caller);
    unawaited(_lease.askToNotify().catchError((Object _) {}));
    if (widget.action case final action?) MiniAppHosts.deliver(_app.id, action);
  }

  /// 用户做的应用更新了（制作页里点了「更新」、恢复了旧版本）：换上新的那版。
  void _installedChanged() {
    if (!_app.userMade) return;
    final now = UserApps.byId(_app.id);
    if (now == null) return;
    if (now.version == _app.version) return;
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
    if (!widget.settings && route != null && route != _route) _live[widget.app.id] = _route = route;
  }

  @override
  void dispose() {
    UserApps.changes.removeListener(_installedChanged);
    if (_route != null && _live[widget.app.id] == _route) _live.remove(widget.app.id);
    _lease.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    final title = widget.settings ? '设置' : app.name;
    final menu = [if (app.userMade && !widget.settings) UserAppMenu(app: app)];
    return FutureBuilder(
      key: ValueKey(_lease),
      future: _lease.host,
      builder: (context, snap) => switch (snap.data) {
        final host? => MiniAppView.shared(
          title: title,
          host: host,
          surface: widget.settings ? settingsSurface : 'app',
          menu: menu,
          // 新应用自己处理没有允许的情况；旧应用不认识，由 App 说明。
          banner: app.api < 2 ? PermissionBanner(lease: _lease) : null,
          media: miniAppMediaFiles(app),
          onFix: switch (app.project) {
            final project? => (error) => unawaited(
              BuildScreen.open(context, ref, project, request: '应用运行时出错：\n$error\n\n请找出原因并修复。'),
            ),
            null => null,
          },
        ),
        null => Scaffold(
          body: RucPage(title: title, actions: menu, children: [RucMessage.loading()]),
        ),
      },
    );
  }
}

/// 应用选过的图在哪（见 [MiniRenderer.media]）。
MediaFiles miniAppMediaFiles(MiniAppManifest app) =>
    (now: (id) => miniAppMedia.fileNow(app.caller, id), find: (id) => miniAppMedia.file(app.caller, id));
