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
import 'mail_permission.dart';
import 'manage_parts.dart';

/// 一个应用的一项权限。
class AppPermissionPage extends ConsumerWidget {
  const AppPermissionPage({super.key, required this.id, required this.permission});

  final String id;

  /// [PermissionNeed.key]。
  final String permission;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final app = allMiniApps.where((a) => a.id == id).firstOrNull;
    final asked = PermissionNeed.ofKey(permission);
    if (app == null || asked == null) return const Scaffold();
    // 读取邮件、整理邮件分开选，放在同一页。
    final mail = asked.permission == AppPermission.mail || asked.permission == AppPermission.mailManage;
    // 整理记录在页面下方：一打开就读，免得滚到那里才出现、把后面的顶下去。
    if (mail) ref.watch(mailTidiesProvider(app.caller));
    return ManagePage(
      title: mail ? permissionName(const PermissionNeed(AppPermission.mail)) : permissionName(asked),
      header: AppLine(app: app),
      builder: (context, manifests) {
        final manifest = manifests[app.caller] ?? const <String, Object?>{};
        final needs = [
          for (final n in appNeeds(app, manifest))
            if (mail
                ? n.need.permission == AppPermission.mail || n.need.permission == AppPermission.mailManage
                : n.need.key == permission)
              n,
        ];
        final uses = [
          for (final u in AppPermissions.uses)
            if (u.app == app.caller && (mail ? PermissionNeed.ofKey(u.key)?.permission.name.startsWith('mail') ?? false : u.key == permission))
              u,
        ];
        return [
          for (final (i, n) in needs.indexed)
            SettingsGroup(
              first: i == 0,
              label: mail ? permissionAction(n.need) : null,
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
          if (mail) MailboxChoices(app: app),
          for (final need in needs.isEmpty ? [asked] : [for (final n in needs) n.need])
            if (_facts(app, manifest, need, needs) case final facts when facts.isNotEmpty)
              SettingsGroup(
                label: needs.length > 1 ? permissionAction(need) : null,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(Gap.l),
                    child: PermissionFacts(facts: facts, spacing: Gap.m),
                  ),
                ],
              ),
          if (mail) MailTidyRows(app: app, most: 5),
          if (uses.isNotEmpty)
            SettingsGroup(
              label: '最近 7 天',
              children: [
                for (final u in uses.take(20))
                  SettingsTile(
                    title: '${dayName(u.at)} ${clockTime(u.at)}',
                    subtitle: needs.length > 1 ? permissionAction(PermissionNeed.ofKey(u.key)!) : null,
                    trailing: u.background ? Text('后台', style: context.type.rowMeta) : null,
                  ),
              ],
            ),
        ];
      },
    );
  }

  /// 用途、范围这几行。
  static List<(String, String)> _facts(
      MiniAppManifest app, Map<String, Object?> manifest, PermissionNeed need, List<AppNeed> needs) {
    final p = need.permission;
    final declared = needs.where((n) => n.need.key == need.key).firstOrNull?.declared;
    final timing = declared == true ? backgroundTiming(manifest, p) : null;
    return [
      if (app.purposes[p]?.use case final purpose?) ('用途', purpose),
      if (p == AppPermission.ai) ('费用', '计入你的模型账户'),
      if (declared == false) ('改动', changedPlaces(manifest, permission: p).join('、')),
      if (permissionRange(need) case final range?) ('范围', range),
      if (permissionNetwork(app, p) case final network?) ('联网', network),
      if (timing != null && !p.action) ('后台', '$timing${p == AppPermission.mailManage ? '整理' : '读取'}'),
    ];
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
          children: [for (final p in AppPermission.values) if (!p.action && p != AppPermission.mailManage) row(p)],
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
