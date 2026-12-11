/// 装在 App 里的迷你应用：清单、打开方式。
///
/// 第一期只有内置的（打包在 assets/miniapp/apps/ 下，用 JSX 写、编译成一个 JS 文件）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities/capability.dart';
import '../design/components.dart';
import '../design/dialogs.dart';
import '../state/capabilities.dart';
import 'app_view.dart';

class MiniAppManifest {
  const MiniAppManifest({required this.id, required this.name, required this.icon, required this.scopes});

  /// 如 `parcels`。能力层里的调用方编号是 `app:parcels`。
  final String id;
  final String name;
  final IconData icon;

  /// 用到的权限范围。内置应用随 App 一起审过，直接算用户同意。
  final Set<String> scopes;

  String get caller => 'app:$id';
  String get bundleAsset => 'assets/miniapp/apps/$id.js';
}

/// 取快递：读取件短信，取件码放在通知栏，快到期时提醒。源码在 miniapps/parcels/。
const parcelsApp = MiniAppManifest(
  id: 'parcels',
  name: '取快递',
  icon: Icons.inventory_2_outlined,
  scopes: {'store', 'notify', 'sms:read', 'clipboard'},
);

/// 内置的迷你应用。
const builtinMiniApps = [parcelsApp];

MiniAppManifest? miniAppByCaller(String caller) =>
    builtinMiniApps.where((a) => a.caller == caller).firstOrNull;

/// 打开一个迷你应用。
Future<void> openMiniApp(BuildContext context, MiniAppManifest app) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MiniAppScreen(app: app)));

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
    return showRucConfirm(c, title: app.name, body: summary, confirm: '确定', dismiss: '取消');
  }
}

class MiniAppScreen extends ConsumerWidget {
  const MiniAppScreen({super.key, required this.app});

  final MiniAppManifest app;

  static Future<(String, String)> _load(String bundle) async =>
      (await rootBundle.loadString('assets/miniapp/runtime.js'), await rootBundle.loadString(bundle));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final registry = ref.watch(capabilityRegistryProvider);
    final caller = _Caller(app, () => context);
    return FutureBuilder(
      future: _load(app.bundleAsset),
      builder: (context, snap) => switch (snap.data) {
        (final runtime, final bundle) => MiniAppView(
            title: app.name,
            runtime: runtime,
            bundle: bundle,
            capabilities: (name, args) => registry.call(name, args, caller),
          ),
        null => Scaffold(body: RucMessage.loading()),
      },
    );
  }
}
