/// 迷你应用对外接口在 App 这一侧：读清单、叫应用跑它公开的动作。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';

import '../capabilities/general/exports.dart';
import '../capabilities/registry.dart';
import 'apps.dart';
import 'background.dart';
import 'user_apps.dart';

/// 应用编译时生成的清单（miniapps/build.mjs）：渠道、短信条件、磁贴、对外接口。
Future<Map<String, Object?>?> loadMiniAppManifest(MiniAppManifest app) async {
  try {
    if (app.manifestPath case final path?) {
      return jsonDecode(await File(path).readAsString()) as Map<String, Object?>;
    }
    return jsonDecode(await rootBundle.loadString('assets/miniapp/apps/${app.id}.manifest.json'))
        as Map<String, Object?>;
  } on FlutterError {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// 应用公开的接口：名字对 {kind, describe, type / input, consequence}。
Future<Map<String, Map<String, Object?>>> miniAppExports(MiniAppManifest app) async =>
    switch (await loadMiniAppManifest(app)) {
      {'exports': final Map<String, Object?> e} => e.cast<String, Map<String, Object?>>(),
      _ => const {},
    };

class MiniAppActions implements AppActions {
  MiniAppActions(this._registry);

  final CapabilityRegistry Function() _registry;

  MiniAppManifest? _app(String id) => allMiniApps.where((a) => a.id == id).firstOrNull;

  @override
  Future<Map<String, ExportedAction>?> actionsOf(String id) async {
    final app = _app(id);
    if (app == null) return null;
    return {
      for (final MapEntry(:key, :value) in (await miniAppExports(app)).entries)
        if (value['kind'] == 'action')
          key: (describe: value['describe'] as String? ?? key, consequence: value['consequence'] as String? ?? 'local'),
    };
  }

  /// 编号是 `export:名字`，参数（JSON）跟在第一个换行后面（见 SDK 的 runExport）。
  @override
  Future<void> run(String id, String name, Object? input) =>
      MiniAppForeground.deliver(_app(id)!, 'export:$name\n${jsonEncode(input)}', _registry);
}
