/// 管理一个迷你应用：启用、权限、对 RUCGo 的改动、后台、版本、删除。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../plugins/switches.dart';
import '../../ui/settings/settings_widgets.dart';
import '../../ui/settings/storage_page.dart' show formatBytes;
import '../apps.dart';
import '../builder/app_look.dart';
import '../builder/build_screen.dart';
import '../builder/user_app_menu.dart' show UserAppVersionsPage;
import '../permissions.dart';
import '../user_apps.dart';
import 'app_care.dart';
import 'manage_parts.dart';
import 'permission_pages.dart';
import 'places.dart';

class MiniAppManagePage extends ConsumerStatefulWidget {
  const MiniAppManagePage({super.key, required this.id});

  final String id;

  @override
  ConsumerState<MiniAppManagePage> createState() => _MiniAppManagePageState();
}

class _MiniAppManagePageState extends ConsumerState<MiniAppManagePage> {
  late MiniAppManifest _app = allMiniApps.firstWhere((a) => a.id == widget.id);
  late Future<int> _bytes = miniAppBytes(_app);

  @override
  void initState() {
    super.initState();
    UserApps.changes.addListener(_changed);
  }

  @override
  void dispose() {
    UserApps.changes.removeListener(_changed);
    super.dispose();
  }

  /// 更新了就换成新的；删了就留着最后的样子，等这一页退出。
  void _changed() {
    final now = allMiniApps.where((a) => a.id == widget.id).firstOrNull;
    if (now == null || !mounted) return;
    setState(() {
      _app = now;
      _bytes = miniAppBytes(now);
    });
  }

  Future<void> _delete() async {
    final nav = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (!await confirmDeleteMiniApp(context, _app) || !mounted) return;
    // 从应用自己的「⋯」进来的，应用那一页也要退掉。
    nav.popUntil((r) => r == route || r.isFirst);
    if (!(route?.isFirst ?? true)) nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    final c = context.colors;
    final t = context.type;
    final container = ProviderScope.containerOf(context, listen: false);
    return ManagePage(
      title: app.name,
      largeTitle: _Head(app: app),
      builder: (context, manifests) {
        final manifest = manifests[app.caller] ?? const <String, Object?>{};
        final needs = appNeeds(app, manifest);
        final changes = changesByArea(manifest);
        final background = backgroundLines(manifest);
        final on = PluginSwitches.isOn(app.caller);
        final failure = PluginSwitches.failure(app.caller);
        final reclaimed = AppPermissions.reclaimed(app.caller);
        return [
          // 重新启用后提示就没了：从原位收起，下面的跟着上来。与下面一组的间距跟提示一起收。
          _notice(
            gap: !reclaimed,
            failure == null ? null : _Notice(
              icon: Icons.error_outline_rounded,
              title: '连续出错，已停用',
              detail: switch (failure.at) {
                final at? => '${at.month}月${at.day}日 ${clockTime(at)}',
                null => null,
              },
              action: switch (app.project) {
                final project? => (
                  '让 Remi 修复',
                  () => unawaited(
                    BuildScreen.open(
                      context,
                      ref,
                      project,
                      request: '应用改动 RUCGo 的部分连续出错，已停用。\n${failure.error ?? ''}\n\n请找出原因并修复。',
                    ),
                  ),
                ),
                null => null,
              },
            ),
          ),
          _notice(
            reclaimed
                ? const _Notice(icon: Icons.hourglass_empty_rounded, title: '权限已收回', detail: '3 个月未使用，再次使用时重新询问')
                : null,
          ),
          SettingsGroup(
            first: true,
            children: [
              // 停用时「设置」收起。两行放在一起：收起以后分组末尾的圆角还在。
              Column(
                children: [
                  SettingsSwitchTile(
                    title: '启用',
                    value: on,
                    onChanged: (v) => unawaited(setMiniAppEnabled(container, app, v)),
                  ),
                  if (hasSettings(manifest))
                    RucExpand(
                      open: on,
                      builder: (context) => SettingsTile(
                        title: '设置',
                        onTap: () => unawaited(openMiniAppSettings(context, app)),
                      ),
                    ),
                ],
              ),
            ],
          ),
          if (needs.isNotEmpty)
            SettingsGroup(
              label: '权限',
              children: [
                for (final (n, status) in permissionRows(needs))
                  PermissionRow(
                    icon: permissionIcon(n.need.permission),
                    title: permissionName(n.need),
                    value: status,
                    onTap: () => pushManage(context, AppPermissionPage(id: app.id, permission: n.need.key)),
                  ),
              ],
            ),
          if (changes.isNotEmpty)
            SettingsGroup(
              label: '对 RUCGo 的改动',
              children: [
                for (final MapEntry(key: area, value: lines) in changes.entries)
                  SettingsTile(title: area.label, subtitle: lines.join('\n')),
              ],
            ),
          if (background.isNotEmpty)
            SettingsGroup(
              label: '后台',
              children: [for (final (icon, text) in background) ManageLine(icon: icon, text: text)],
            ),
          if (needs.isNotEmpty)
            SettingsGroup(
              children: [
                SettingsSwitchTile(
                  title: '长期未使用时收回权限',
                  value: !AppPermissions.keeps(app.caller),
                  onChanged: (v) => unawaited(AppPermissions.setKeep(app.caller, !v)),
                ),
              ],
            ),
          SettingsGroup(
            children: [
              if (app.project case final project?) ...[
                SettingsTile(title: '修改', onTap: () => unawaited(BuildScreen.open(context, ref, project))),
                SettingsTile(
                  title: '版本记录',
                  value: '第 ${app.version ?? 1} 版',
                  onTap: () => pushManage(context, UserAppVersionsPage(app: app)),
                ),
              ],
              SettingsTile(
                title: '占用空间',
                trailing: FutureBuilder(
                  future: _bytes,
                  // 算好了淡入，更新后变了就滚过去。
                  builder: (context, snap) => RucSwitcher(
                    alignment: Alignment.centerRight,
                    child: snap.hasData
                        ? RucNumberText(
                            formatBytes(snap.data!),
                            key: const ValueKey(true),
                            value: snap.data,
                            style: t.rowMeta.copyWith(color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()]),
                          )
                        : const SizedBox.shrink(key: ValueKey(false)),
                  ),
                ),
              ),
            ],
          ),
          if (app.userMade)
            SettingsGroup(children: [SettingsTile(title: '删除', destructive: true, onTap: () => unawaited(_delete()))]),
        ];
      },
    );
  }
}

/// 最上面的提示：没了就收起。
Widget _notice(Widget? notice, {bool gap = true}) => RucMaybe(
  child: notice == null ? null : Padding(padding: EdgeInsets.only(bottom: gap ? Gap.l : 0), child: notice),
);

class _Head extends StatelessWidget {
  const _Head({required this.app});

  final MiniAppManifest app;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return ListenableBuilder(
      listenable: PluginSwitches.changes,
      builder: (context, _) => Row(
        spacing: Gap.m,
        children: [
          manageIcon(app, 60, faded: false),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(app.name, style: t.heading),
                if (app.description case final d? when d.isNotEmpty) Text(d, style: t.rowMeta),
              ],
            ),
          ),
          // 停用时淡掉，位置留着：宽度一让，说明就要重新折行。
          _whenOn(MiniPillButton(label: '打开', onTap: () => unawaited(openMiniApp(context, app)))),
        ],
      ),
    );
  }
}

extension on _Head {
  Widget _whenOn(Widget button) {
    final on = PluginSwitches.isOn(app.caller);
    return RucSwitcher(
      fast: true,
      scale: true,
      alignment: Alignment.center,
      child: on
          ? KeyedSubtree(key: const ValueKey(true), child: button)
          : Visibility.maintain(
              key: const ValueKey(false),
              visible: false,
              child: IgnorePointer(child: ExcludeSemantics(child: ExcludeFocus(child: button))),
            ),
    );
  }
}

/// 页面最上面要说的一件事。
class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.title, this.detail, this.action});

  final IconData icon;
  final String title;
  final String? detail;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Container(
      margin: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, 0),
      padding: EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, action == null ? Gap.l : Gap.xs),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Gap.m,
        children: [
          Icon(icon, size: 22, color: c.warning),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.rowTitle),
                if (detail case final d?)
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text(d, style: t.rowMeta)),
                if (action case (final label, final onTap)?)
                  Transform.translate(
                    // 字与标题左对齐，可点区域仍是整块。
                    offset: const Offset(-Gap.m, 0),
                    child: RucTextButton(label: label, onPressed: onTap),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
