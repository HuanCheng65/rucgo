/// 设置 › 迷你应用：装着的都有哪些，权限管理与使用记录从这里进。
library;

import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../plugins/switches.dart';
import '../../ui/settings/settings_widgets.dart';
import '../apps.dart';
import '../builder/app_look.dart';
import '../user_apps.dart';
import 'app_page.dart';
import 'manage_parts.dart';
import 'permission_pages.dart';
import 'places_page.dart';

class MiniAppsPage extends StatelessWidget {
  const MiniAppsPage({super.key});

  @override
  Widget build(BuildContext context) => ManagePage(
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
          PermissionRow(
            icon: Icons.dashboard_customize_outlined,
            title: '应用的改动',
            onTap: () => pushManage(context, const AppPlacesPage()),
          ),
        ],
      ),
      if (allMiniApps.isEmpty)
        const Padding(padding: EdgeInsets.only(top: Gap.xxl), child: RucMessage(text: '暂无迷你应用'))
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
    final places = changedPlaces(manifest);
    return SettingsTile(
      leading: manageIcon(app, 40),
      title: app.name,
      subtitle: places.isEmpty ? null : '改动：${places.join('、')}',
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
