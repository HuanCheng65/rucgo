/// 用户自己做的应用：存在 App 的私有目录里，与内置应用一起出现在各处（底栏、后台叫醒、
/// 对外接口）。
///
/// ```
/// <支持目录>/miniapps/index.json             装上的应用：[{id, name, icon, …, project, version}]
/// <支持目录>/miniapps/projects/<项目>/…       写应用的项目（草稿与各版本，见 AppProject）
/// <支持目录>/miniapps/installed/<id>/app.js   装上的那一版编译好的代码
/// <支持目录>/miniapps/installed/<id>/manifest.json  那一版的声明与对外接口
/// ```
///
/// 界面 isolate 启动时、后台 isolate 被叫醒时各读一次（[load]）。装、删只在界面 isolate。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../capabilities/platform.dart' show ChannelSmsInbox;
import '../capabilities/permissions.dart';
import '../plugins/switches.dart';
import '../workspace/workspace.dart' show DirMount;
import 'apps.dart';
import 'permissions.dart';
import 'render.dart' show miniIcon;
import 'studio/project.dart';

/// 内置的与用户做的，内置的在前。
List<MiniAppManifest> get allMiniApps => [...builtinMiniApps, ...UserApps.installed];

abstract final class UserApps {
  static Directory? _root;

  /// 装上的应用，按装上的先后。
  static List<MiniAppManifest> installed = const [];

  /// 装、删、更新后加一。界面跟着重画。
  static final changes = ValueNotifier<int>(0);

  static Future<Directory> root() async =>
      _root ??= Directory('${(await getApplicationSupportDirectory()).path}/miniapps');

  /// 测试用：换一个根目录，清空已读的。
  @visibleForTesting
  static void useRoot(Directory dir) {
    _root = dir;
    PluginSwitches.useRoot(dir);
    AppPermissions.useRoot(dir);
    installed = const [];
  }

  static Future<void> load() async {
    await PluginSwitches.load();
    final index = File('${(await root()).path}/index.json');
    if (!await index.exists()) {
      installed = const [];
      return;
    }
    try {
      final list = jsonDecode(await index.readAsString()) as List<Object?>;
      installed = [
        for (final j in list.whereType<Map<String, Object?>>()) ?await _manifest(j),
      ];
    } on Object catch (e) {
      debugPrint('读应用名册失败：$e');
      installed = const [];
    }
    await AppPermissions.load(await root(), installed);
    changes.value++;
  }

  static Future<MiniAppManifest?> _manifest(Map<String, Object?> j) async {
    final id = j['id'] as String?;
    if (id == null) return null;
    final dir = '${(await root()).path}/installed/$id';
    final every = j['every'] as int?;
    final declared = DeclaredPermissions.of(j);
    return MiniAppManifest(
      id: id,
      name: j['name'] as String? ?? id,
      icon: miniIcon(j['icon'] as String?) ?? Icons.widgets_outlined,
      iconName: j['icon'] as String?,
      description: j['description'] as String?,
      scopes: declared.granted,
      api: declared.api,
      purposes: declared.purposes,
      every: every == null ? null : Duration(minutes: every),
      events: {...?(j['events'] as List<Object?>?)?.whereType<String>()},
      bundlePath: '$dir/app.js',
      manifestPath: '$dir/manifest.json',
      project: j['project'] as String?,
      version: j['version'] as int?,
      changesApp: j['changes'] == true,
      replaces: {...?(j['replaces'] as List<Object?>?)?.whereType<String>()},
    );
  }

  static MiniAppManifest? byId(String id) => installed.where((a) => a.id == id).firstOrNull;

  /// 项目目录名对的那个已装应用（从项目打开制作页时用来认「这是改已有的」）。
  static MiniAppManifest? byProject(String project) => installed.where((a) => a.project == project).firstOrNull;

  /// 有没有做过编号为 [name] 的项目。
  static Future<bool> hasProject(String name) async =>
      RegExp(r'^\w+$').hasMatch(name) && Directory('${(await root()).path}/projects/$name').existsSync();

  static Future<AppProject> project(String name) async => AppProject(Directory('${(await root()).path}/projects/$name'));

  /// 装上的应用的源码（装的那一版存下的文件），给外壳挂在 `/apps/<id>`，只读。
  static Future<List<DirMount>> sourceMounts() async => [
        for (final a in installed)
          if ((a.project, a.version) case (final String project, final int version))
            DirMount('/apps/${a.id}', (await UserApps.project(project)).versionPath(version), readOnly: true),
      ];

  /// 制作中的应用：说过话、还没添加的项目，最近动过的在前。
  static Future<List<BuildDraft>> drafts() async {
    final dir = Directory('${(await root()).path}/projects');
    if (!await dir.exists()) return const [];
    final out = <(BuildDraft, DateTime)>[];
    await for (final e in dir.list()) {
      if (e is! Directory) continue;
      final name = e.path.substring(e.path.lastIndexOf('/') + 1);
      if (byProject(name) != null) continue;
      final project = AppProject(e);
      final touched = await project.touched;
      if (touched == null) continue;
      final app = await _appJson(project);
      out.add((
        BuildDraft(
          project: name,
          name: switch (app['name']) {
            final String n when n.trim().isNotEmpty => n.trim(),
            _ => await project.name() ?? '新应用',
          },
          icon: miniIcon(app['icon'] as String?) ?? Icons.widgets_outlined,
        ),
        touched,
      ));
    }
    out.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final (d, _) in out) d];
  }

  static Future<Map<String, Object?>> _appJson(AppProject project) async {
    try {
      final text = (await project.draft())['app.json'];
      return text == null ? const {} : jsonDecode(text) as Map<String, Object?>;
    } on Object {
      return const {};
    }
  }

  /// 新项目的目录名。
  static String newProjectName() => 'p${DateTime.now().millisecondsSinceEpoch}';

  /// 给新应用一个不与已有的重的编号：[wanted] 被内置或别的项目占了就加 -2、-3……
  static String freeId(String wanted, {String? project}) {
    bool taken(String id) =>
        builtinMiniApps.any((a) => a.id == id) || installed.any((a) => a.id == id && a.project != project);
    if (!taken(wanted)) return wanted;
    for (var n = 2;; n++) {
      if (!taken('$wanted-$n')) return '$wanted-$n';
    }
  }

  /// 装上（或更新到）[project] 的第 [version] 版。[appJson] 是那一版的 app.json，[bundle]
  /// 是编译好的代码，[declared] 与 [exports] 来自试跑（见 MiniAppHost.inspect）。
  static Future<MiniAppManifest> install({
    required String id,
    required String project,
    required int version,
    required Map<String, Object?> appJson,
    required String bundle,
    Map<String, Object?> declared = const {},
    Map<String, Object?> exports = const {},
  }) async {
    final base = await root();
    final dir = Directory('${base.path}/installed/$id');
    await dir.create(recursive: true);
    await File('${dir.path}/app.js').writeAsString(bundle);
    await File('${dir.path}/manifest.json').writeAsString(jsonEncode({...declared, 'exports': exports}));
    final every = declared['every'];
    final entry = <String, Object?>{
      'id': id,
      'name': appJson['name'],
      'icon': appJson['icon'],
      'description': appJson['description'],
      'scopes': appJson['scopes'],
      'api': ?appJson['api'],
      'permissions': ?appJson['permissions'],
      if (every is num && every.isFinite) 'every': every.round(),
      if (declared['events'] case final List<Object?> events when events.isNotEmpty) 'events': events.toSet().toList(),
      'project': project,
      'version': version,
    };
    if (declared['replaces'] case final List<Object?> replaces when replaces.isNotEmpty) entry['replaces'] = replaces.toSet().toList();
    if (manifestChangesApp({...declared, 'exports': exports})) entry['changes'] = true;
    final list = [for (final a in await _entries()) if (a['id'] != id && a['project'] != project) a, entry];
    await _write(list);
    await load();
    final app = byId(id)!;
    // 上一版出错停用的，新的一版重新启用。用户自己停用的不动。
    if (PluginSwitches.failed(app.caller)) await PluginSwitches.forget(app.caller);
    return app;
  }

  /// 删掉应用：名册、装上的代码、项目（草稿与版本）都删，存储里的数据另由调用处清。
  static Future<void> remove(String id) async {
    final base = await root();
    final app = byId(id);
    await _write([for (final a in await _entries()) if (a['id'] != id) a]);
    await PluginSwitches.forget(app?.caller ?? 'app:$id');
    await AppPermissions.forget(app?.caller ?? 'app:$id');
    // 不再为它的短信叫醒后台。
    try {
      await ChannelSmsInbox.forPlatform?.unwatch(app?.caller ?? 'app:$id');
    } catch (_) {}
    final dir = Directory('${base.path}/installed/$id');
    if (await dir.exists()) await dir.delete(recursive: true);
    if (app?.project case final p?) {
      final project = Directory('${base.path}/projects/$p');
      if (await project.exists()) await project.delete(recursive: true);
    }
    await load();
  }

  /// 删掉一个制作中、还没添加的项目（草稿、版本、制作对话）。已添加的走 [remove]。
  static Future<void> removeDraft(String project) async {
    if (byProject(project) != null) return;
    final dir = Directory('${(await root()).path}/projects/$project');
    if (await dir.exists()) await dir.delete(recursive: true);
    changes.value++;
  }

  static Future<List<Map<String, Object?>>> _entries() async {
    final index = File('${(await root()).path}/index.json');
    if (!await index.exists()) return [];
    try {
      return [...(jsonDecode(await index.readAsString()) as List<Object?>).whereType<Map<String, Object?>>()];
    } on Object {
      return [];
    }
  }

  static Future<void> _write(List<Map<String, Object?>> list) async {
    final index = File('${(await root()).path}/index.json');
    await index.parent.create(recursive: true);
    final tmp = File('${index.path}.tmp');
    await tmp.writeAsString(jsonEncode(list));
    await tmp.rename(index.path);
  }
}

/// 装上的用户应用，装、删、更新后跟着变。
/// 制作中的一个应用（服务页「我的」里列出来，点了回到制作页）。
class BuildDraft {
  const BuildDraft({required this.project, required this.name, required this.icon});

  final String project;
  final String name;
  final IconData icon;
}

/// 制作中的应用，装、删、存了一轮对话后重读。
final buildDraftsProvider = FutureProvider<List<BuildDraft>>((ref) {
  void changed() => ref.invalidateSelf();
  UserApps.changes.addListener(changed);
  ref.onDispose(() => UserApps.changes.removeListener(changed));
  return UserApps.drafts();
});
