/// 权限的几页：一个应用的一项、按权限看、一项权限哪些应用能用、使用记录。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../capabilities/permissions.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../state/capabilities.dart';
import '../../ui/settings/settings_widgets.dart';
import '../apps.dart';
import '../builder/app_look.dart';
import '../permission_dialog.dart' show PermissionFacts;
import '../permissions.dart';
import '../user_apps.dart';
import 'app_care.dart';
import 'manage_parts.dart';

/// 一个应用的一项权限。
class AppPermissionPage extends StatelessWidget {
  const AppPermissionPage({super.key, required this.id, required this.permission});

  final String id;

  /// [PermissionNeed.key]。
  final String permission;

  @override
  Widget build(BuildContext context) {
    final app = allMiniApps.where((a) => a.id == id).firstOrNull;
    final asked = PermissionNeed.ofKey(permission);
    if (app == null || asked == null) return const Scaffold();
    return ManagePage(
      title: permissionName(asked),
      header: Padding(
        padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.l),
        child: Row(
          spacing: Gap.s,
          children: [
            manageIcon(app, 24, faded: false),
            Text(app.name, style: context.type.body.copyWith(color: context.colors.textSecondary)),
          ],
        ),
      ),
      builder: (context, manifests) {
        final manifest = manifests[app.caller] ?? const <String, Object?>{};
        final n = appNeeds(app, manifest).where((n) => n.need.key == permission).firstOrNull;
        final purpose = app.purposes[asked.permission]?.use;
        final range = permissionRange(n?.need ?? asked);
        final timing = n != null && n.declared ? backgroundTiming(manifest, asked.permission) : null;
        final facts = [
          if (purpose != null) ('用途', purpose),
          if (asked.permission == AppPermission.ai) ('费用', '计入你的模型账户'),
          if (n != null && !n.declared) ('改动', changedPlaces(manifest, permission: asked.permission).join('、')),
          if (range != null) ('范围', range),
          if (timing != null && !asked.permission.action) ('后台', '$timing读取'),
        ];
        final uses = [
          for (final u in AppPermissions.uses)
            if (u.app == app.caller && u.key == permission) u,
        ];
        return [
          if (n != null)
            SettingsGroup(
              first: true,
              children: n.two
                  ? [
                      SettingsSwitchTile(
                        title: '允许',
                        value: n.allowed,
                        onChanged: (v) => _set(context, n, v ? PermissionLevel.always : PermissionLevel.denied),
                      ),
                    ]
                  : [
                      for (final level in PermissionLevel.values)
                        SettingsChoiceTile(
                          title: permissionLevelName(level),
                          subtitle: level == PermissionLevel.always ? '包括在后台时' : null,
                          selected: n.level == level,
                          onTap: () => _set(context, n, level),
                        ),
                    ],
            ),
          if (facts.isNotEmpty)
            SettingsGroup(
              children: [
                Padding(
                  padding: const EdgeInsets.all(Gap.l),
                  child: PermissionFacts(facts: facts, spacing: Gap.m),
                ),
              ],
            ),
          if (uses.isNotEmpty)
            SettingsGroup(
              label: '最近 7 天',
              children: [
                for (final u in uses.take(20))
                  SettingsTile(
                    title: '${dayName(u.at)} ${clockTime(u.at)}',
                    trailing: u.background ? Text('后台', style: context.type.rowMeta) : null,
                  ),
              ],
            ),
        ];
      },
    );
  }

  void _set(BuildContext context, AppNeed n, PermissionLevel level) {
    unawaited(n.set(level));
    if (n.need.permission == AppPermission.notify && level == PermissionLevel.denied) {
      final registry = ProviderScope.containerOf(context, listen: false).read(capabilityRegistryProvider);
      unawaited(withdrawNotifications(registry, n.app));
    }
  }
}

/// 按权限看：每一项有几个应用能用。
class PermissionManagerPage extends StatelessWidget {
  const PermissionManagerPage({super.key});

  @override
  Widget build(BuildContext context) => ManagePage(
    title: '权限管理',
    builder: (context, manifests) {
      final all = [for (final app in allMiniApps) ...appNeeds(app, manifests[app.caller] ?? const {})];
      Widget row(AppPermission p) {
        final n = {for (final x in all) if (x.need.permission == p && x.allowed) x.app.id}.length;
        return PermissionRow(
          icon: permissionIcon(p),
          title: permissionName(PermissionNeed(p)),
          value: n == 0 ? null : '$n 个',
          onTap: () => pushManage(context, PermissionAppsPage(permission: p)),
        );
      }

      return [
        SettingsGroup(
          first: true,
          label: '个人数据',
          children: [for (final p in AppPermission.values) if (!p.action) row(p)],
        ),
        SettingsGroup(label: '功能', children: [for (final p in AppPermission.values) if (p.action) row(p)]),
      ];
    },
  );
}

/// 哪些应用能用一项权限，按选择分组。
class PermissionAppsPage extends StatelessWidget {
  const PermissionAppsPage({super.key, required this.permission});

  final AppPermission permission;

  @override
  Widget build(BuildContext context) => ManagePage(
    title: permissionName(PermissionNeed(permission)),
    builder: (context, manifests) {
      final groups = <String, List<AppNeed>>{};
      for (final app in allMiniApps) {
        for (final n in appNeeds(app, manifests[app.caller] ?? const {})) {
          if (n.need.permission != permission) continue;
          final label = switch (n.level) {
            null => '未询问',
            final level when permission.levels => permissionLevelName(level),
            _ => n.allowed ? '允许' : '不允许',
          };
          (groups[label] ??= []).add(n);
        }
      }
      if (groups.isEmpty) {
        return const [Padding(padding: EdgeInsets.only(top: Gap.xxl), child: RucMessage(text: '暂无迷你应用使用'))];
      }
      const order = ['始终允许', '允许', '使用时允许', '每次询问', '不允许', '未询问'];
      final labels = [for (final l in order) if (groups.containsKey(l)) l];
      return [
        for (final (i, label) in labels.indexed)
          SettingsGroup(
            first: i == 0,
            label: label,
            children: [
              for (final n in groups[label]!)
                SettingsTile(
                  leading: manageIcon(n.app, 40),
                  title: n.app.name,
                  subtitle: n.need.target == null ? null : permissionName(n.need),
                  onTap: () => pushManage(context, AppPermissionPage(id: n.app.id, permission: n.need.key)),
                ),
            ],
          ),
      ];
    },
  );
}

/// 最近 7 天谁用过什么。
class PermissionLogPage extends StatelessWidget {
  const PermissionLogPage({super.key});

  @override
  Widget build(BuildContext context) => ManagePage(
    title: '使用记录',
    builder: (context, manifests) {
      final days = <String, List<(MiniAppManifest, PermissionUse)>>{};
      for (final u in AppPermissions.uses) {
        if (miniAppByCaller(u.app) case final app?) (days[dayName(u.at)] ??= []).add((app, u));
      }
      if (days.isEmpty) {
        return const [Padding(padding: EdgeInsets.only(top: Gap.xxl), child: RucMessage(text: '最近 7 天暂无记录'))];
      }
      final meta = context.type.rowMeta;
      return [
        for (final (i, MapEntry(key: day, value: uses)) in days.entries.indexed)
          SettingsGroup(
            first: i == 0,
            label: day,
            children: [
              for (final (app, u) in uses)
                SettingsTile(
                  leading: manageIcon(app, 36),
                  title: permissionName(PermissionNeed.ofKey(u.key)!),
                  subtitle: app.name,
                  trailing: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [Text(clockTime(u.at), style: meta), if (u.background) Text('后台', style: meta)],
                  ),
                  onTap: () => pushManage(context, AppPermissionPage(id: app.id, permission: u.key)),
                ),
            ],
          ),
      ];
    },
  );
}
