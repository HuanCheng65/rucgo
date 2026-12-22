/// 用户做的应用顶栏右边的「⋯」：修改、版本记录、删除应用。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../capabilities/capability.dart';
import '../../capabilities/registry.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../state/capabilities.dart';
import '../../state/today_tiles.dart';
import '../apps.dart';
import '../studio/project.dart';
import '../../plugins/switches.dart';
import '../user_apps.dart';
import 'build_job.dart';
import 'build_screen.dart';

class UserAppMenu extends ConsumerWidget {
  const UserAppMenu({super.key, required this.app});

  final MiniAppManifest app;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ValueListenableBuilder(
    valueListenable: PluginSwitches.changes,
    builder: (context, _, _) => _menu(context, ref, changing: PluginSwitches.isOn(app.caller)),
  );

  /// [changing] 是它对 App 的改动开着。
  Widget _menu(BuildContext context, WidgetRef ref, {required bool changing}) {
    final project = app.project;
    return RucMenu(
      semanticLabel: '更多',
      groups: [
        [
          RucMenuItem(
            icon: Icons.edit_outlined,
            label: '修改',
            onTap: project == null ? null : () => unawaited(BuildScreen.open(context, ref, project)),
          ),
          RucMenuItem(
            icon: Icons.history,
            label: '版本记录',
            onTap: project == null
                ? null
                : () => unawaited(
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => UserAppVersionsPage(app: app))),
                  ),
          ),
        ],
        if (app.changesApp)
          [
            RucMenuItem(
              icon: Icons.tune,
              label: changing ? '停用对 App 的改动' : '恢复对 App 的改动',
              onTap: () => unawaited(PluginSwitches.set(app.caller, !changing)),
            ),
          ],
        [
          RucMenuItem(
            icon: Icons.delete_outline,
            label: '删除应用',
            destructive: true,
            onTap: () => unawaited(_delete(context, ref)),
          ),
        ],
      ],
      triggerBuilder: (context, toggle) => RucBarAction(icon: Icons.more_horiz, tooltip: '更多', onPressed: toggle),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showRucConfirm(
      context,
      title: '删除「${app.name}」',
      body: '应用和它存的数据都会删除，不能恢复。',
      confirm: '删除',
      dismiss: '取消',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final nav = Navigator.of(context);
    await deleteUserApp(ref.read(capabilityRegistryProvider), app);
    await ref.read(todayTilesProvider.notifier).removeEverywhere(app.caller);
    await miniAppTileStore.delete(app.caller);
    if (app.project case final p?) ref.read(buildJobsProvider).forget(p);
    nav.pop();
  }
}

/// 删掉应用与它存的数据。
Future<void> deleteUserApp(CapabilityRegistry registry, MiniAppManifest app) async {
  final caller = _StoreCaller(app);
  try {
    final keys = await registry.call('store.keys', const {}, caller);
    for (final key in (keys as List<Object?>? ?? const []).whereType<String>()) {
      await registry.call('store.delete', {'key': key}, caller);
    }
  } on Object catch (e) {
    debugPrint('清应用数据失败：$e');
  }
  try {
    await miniAppMedia.clear(app.caller);
  } on Object catch (e) {
    debugPrint('清应用的图失败：$e');
  }
  await UserApps.remove(app.id);
}

class _StoreCaller implements CapabilityCaller {
  _StoreCaller(this.app);
  final MiniAppManifest app;
  @override
  String get id => app.caller;
  @override
  String get name => app.name;
  @override
  Set<String> get scopes => const {'store'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

/// 版本记录：每版一行，改了什么、什么时候；点一行回到那一版。
class UserAppVersionsPage extends ConsumerStatefulWidget {
  const UserAppVersionsPage({super.key, required this.app});

  final MiniAppManifest app;

  @override
  ConsumerState<UserAppVersionsPage> createState() => _UserAppVersionsPageState();
}

class _UserAppVersionsPageState extends ConsumerState<UserAppVersionsPage> {
  late Future<List<AppVersion>> _versions = _load();
  int? _restoring;

  Future<List<AppVersion>> _load() async =>
      (await (await UserApps.project(widget.app.project!)).versions()).reversed.toList();

  int? get _current => UserApps.byId(widget.app.id)?.version;

  Future<void> _restore(AppVersion v) async {
    final ok = await showRucConfirm(
      context,
      title: '恢复到第 ${v.number} 版',
      body: '应用换成第 ${v.number} 版，之后的版本仍留在记录里。',
      confirm: '恢复',
      dismiss: '取消',
    );
    if (!ok || !mounted) return;
    setState(() => _restoring = v.number);
    try {
      final job = await ref.read(buildJobsProvider).open(widget.app.project!);
      await job.restore(v.number);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showRucSnackBar('已恢复到第 ${v.number} 版');
      setState(() => _versions = _load());
    } on Object catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showRucSnackBar(buildErrorText(e));
    } finally {
      if (mounted) setState(() => _restoring = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final format = DateFormat('M 月 d 日 HH:mm');
    return Scaffold(
      body: FutureBuilder(
        future: _versions,
        builder: (context, snap) => RucPage(
          title: '版本记录',
          children: switch (snap.data) {
            null => [RucMessage.loading()],
            [] => [const RucMessage(text: '暂无版本记录')],
            final list => [
              for (final (i, v) in list.indexed)
                RucGroupedItem(
                  first: i == 0,
                  last: i == list.length - 1,
                  child: RucListRow(
                    title: '第 ${v.number} 版',
                    meta: [if (v.note.isNotEmpty) v.note, format.format(v.at)].join('\n'),
                    badge: v.number == _current ? '当前' : null,
                    trailing: _restoring == v.number
                        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : null,
                    onTap: v.number == _current || _restoring != null ? null : () => _restore(v),
                  ),
                ),
              const SizedBox(height: Gap.xxl),
            ],
          },
        ),
      ),
    );
  }
}
