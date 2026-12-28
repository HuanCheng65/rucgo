/// 设置 › 迷你应用：装着的都有哪些，权限管理与使用记录从这里进。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../plugins/switches.dart';
import '../../ui/settings/settings_widgets.dart';
import '../apps.dart';
import '../builder/build_screen.dart';
import '../user_apps.dart';
import 'app_page.dart';
import 'manage_parts.dart';
import 'permission_pages.dart';
import 'places.dart';
import 'places_page.dart';

class MiniAppsPage extends ConsumerWidget {
  const MiniAppsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ManagePage(
    title: '迷你应用',
    builder: (context, manifests) => [
      SettingsGroup(
        first: true,
        children: [
          PermissionRow(
            icon: Icons.verified_user_outlined,
            title: '权限管理',
            onTap: () => pushManage(context, const PermissionManagerPage()),
          ),
          PermissionRow(
            icon: Icons.history,
            title: '使用记录',
            onTap: () => pushManage(context, const PermissionLogPage()),
          ),
          if (ref.watch(appChangesProvider).isNotEmpty)
            PermissionRow(
              icon: Icons.dashboard_customize_outlined,
              title: '应用的改动',
              onTap: () => pushManage(context, const AppPlacesPage()),
            ),
        ],
      ),
      if (allMiniApps.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: Gap.xxl),
          child: RucMessage(
            text: '暂无迷你应用',
            actionLabel: '新建应用',
            onAction: () => unawaited(BuildScreen.create(context, ref)),
          ),
        )
      else
        SettingsGroup(
          label: '已添加',
          children: [for (final app in allMiniApps) _AppRow(app: app, manifest: manifests[app.caller] ?? const {})],
        ),
    ],
  );
}

class _AppRow extends StatelessWidget {
  const _AppRow({required this.app, required this.manifest});

  final MiniAppManifest app;
  final Map<String, Object?> manifest;

  @override
  Widget build(BuildContext context) {
    final failed = PluginSwitches.failed(app.caller);
    final places = changesByArea(manifest).keys;
    return SettingsTile(
      leading: manageIcon(app, 40),
      title: app.name,
      subtitle: places.isEmpty ? null : '改动：${places.map((p) => p.label).join('、')}',
      value: failed
          ? '出错停用'
          : PluginSwitches.isOn(app.caller)
          ? null
          : '已停用',
      valueColor: failed ? context.colors.warning : null,
      onTap: () => pushManage(context, MiniAppManagePage(id: app.id)),
    );
  }
}
