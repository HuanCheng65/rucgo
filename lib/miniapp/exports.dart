/// 迷你应用对外接口在 App 这一侧：读清单、叫应用跑它公开的动作。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';

import '../capabilities/general/exports.dart';
import '../capabilities/registry.dart';
import '../plugins/miniapp_plugin.dart' show HookStopped, MiniAppHookCalls;
import '../plugins/switches.dart';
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

  /// 停用了的当作没有。
  MiniAppManifest? _app(String id) =>
      allMiniApps.where((a) => a.id == id && PluginSwitches.isOn(a.caller)).firstOrNull;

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

  /// 新应用（清单里写着 replies）做完会交回结果；以前做的只能交给它，不知道做成没有。
  @override
  Future<({bool known, Object? result})> run(String id, String name, Object? input) async {
    final app = _app(id) ?? (throw AppActionFailed('没有应用 $id'));
    final replies = (await miniAppExports(app))[name]?['replies'] == true;
    if (!replies) {
      // 参数（JSON）跟在第一个换行后面（见 SDK 的 runExport）。
      await MiniAppForeground.deliver(app, 'export:$name\n${jsonEncode(input)}', _registry);
      return (known: false, result: null);
    }
    try {
      final result = await MiniAppHookCalls.call(
        app.caller,
        (call) => unawaited(
          MiniAppForeground.deliver(app, 'call:$name\n${jsonEncode({'call': call, 'input': input})}', _registry).then(
            (open) {
              // 不出界面跑完了还没交结果，就是没做完，不用等到超时。
              if (!open) MiniAppHookCalls.answer(app.caller, call, false, '应用没有做完');
            },
            onError: (Object e) => MiniAppHookCalls.answer(app.caller, call, false, '应用没有启动：$e'),
          ),
        ),
        timeout: actionLimit,
      );
      return (known: true, result: result);
    } on StateError catch (e) {
      throw AppActionFailed(e.message);
    } on HookStopped catch (e) {
      throw AppActionFailed(e.reason);
    } on TimeoutException {
      throw AppActionFailed('等了 ${actionLimit.inSeconds} 秒还没有结果，可能已经做了一部分');
    }
  }

  /// 一个动作最多等多久。
  static const actionLimit = Duration(seconds: 30);
}
