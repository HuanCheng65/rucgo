/// 用户做的应用顶栏右边的「⋯」：设置、管理、修改、版本记录、删除。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/floating.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../ui/assistant/answer_markdown.dart' show plainAnswer;
import '../../ui/failure.dart' show RucFailure;
import '../apps.dart';
import '../manage/app_care.dart';
import '../manage/app_page.dart';
import '../manage/manage_parts.dart' show miniAppManifestsProvider, pushManage;
import '../studio/project.dart';
import '../user_apps.dart';
import 'build_job.dart';
import 'build_screen.dart';

class UserAppMenu extends ConsumerWidget implements RucBarItem {
  const UserAppMenu({super.key, required this.app});

  final MiniAppManifest app;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project = app.project;
    final manifest = ref.watch(miniAppManifestsProvider).value?[app.caller];
    return RucMenu(
      semanticLabel: '更多',
      groups: [
        [
          if (hasSettings(manifest) && !opensToSettings(manifest))
            RucMenuItem(
              icon: Icons.settings_outlined,
              label: '设置',
              onTap: () => unawaited(openMiniAppSettings(context, app)),
            ),
          RucMenuItem(
            icon: Icons.tune,
            label: '管理',
            onTap: () => pushManage(context, MiniAppManagePage(id: app.id)),
          ),
          RucMenuItem(
            icon: Icons.edit_outlined,
            label: '修改',
            onTap: project == null ? null : () => unawaited(BuildScreen.open(context, ref, project)),
          ),
          RucMenuItem(
            icon: Icons.history,
            label: '版本记录',
            onTap: project == null ? null : () => pushManage(context, UserAppVersionsPage(app: app)),
          ),
        ],
        [
          RucMenuItem(
            icon: Icons.delete_outline,
            label: '删除',
            destructive: true,
            onTap: () => unawaited(_delete(context)),
          ),
        ],
      ],
      triggerBuilder: (context, toggle) => RucBarAction(icon: Icons.more_horiz, tooltip: '更多', onPressed: toggle),
    );
  }

  Future<void> _delete(BuildContext context) async {
    final nav = Navigator.of(context);
    if (await confirmDeleteMiniApp(context, app)) nav.maybePop();
  }
}

/// 版本记录：每版一行，改了什么、什么时候；点一行回到那一版，提示条上能撤销。草稿里有没存成
/// 版本的改动时撤销不回来，先确认。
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
    final messenger = ScaffoldMessenger.of(context);
    final before = _current;
    setState(() => _restoring = v.number);
    try {
      final job = await ref.read(buildJobsProvider).open(widget.app.project!);
      final loses = await job.project.unsaved;
      if (!mounted) return;
      if (loses &&
          !await showRucConfirm(
            context,
            title: '恢复到第 ${v.number} 版',
            body: '上次交付以后修改的内容将丢失，无法恢复。',
            confirm: '恢复',
            dismiss: '取消',
            destructive: true,
          )) {
        return;
      }
      await _switch(messenger, job, v.number, undo: loses ? null : before);
    } on Object catch (e) {
      if (messenger.mounted) messenger.showRucSnackBar(buildErrorText(e));
    } finally {
      if (mounted) setState(() => _restoring = null);
    }
  }

  /// 换成第 [n] 版；[undo] 不为空时提示条上能换回那一版，离开这一页以后也能。
  Future<void> _switch(ScaffoldMessengerState messenger, BuildJob job, int n, {int? undo}) async {
    // 撤销也走这里：换的途中别的几行同样不能点。
    if (mounted) setState(() => _restoring = n);
    try {
      await job.restore(n);
    } finally {
      if (mounted) setState(() => _restoring = null);
    }
    if (mounted) setState(() { _versions = _load(); });
    if (!messenger.mounted) return;
    messenger.showRucSnackBar(
      '已恢复到第 $n 版',
      replace: true,
      action: undo == null
          ? null
          : SnackBarAction(
              label: '撤销',
              onPressed: () => unawaited(
                _switch(messenger, job, undo).catchError((Object e) {
                  if (messenger.mounted) messenger.showRucSnackBar(buildErrorText(e));
                }),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final format = DateFormat('M月d日 HH:mm');
    return Scaffold(
      body: FutureBuilder(
        future: _versions,
        builder: (context, snap) => RucPage(
          title: '版本记录',
          children: [
            // 读好了、读不出来、重试：原处交替。
            RucSwitcher(
              child: KeyedSubtree(
                key: ValueKey(snap.data == null ? (snap.hasError ? 'error' : 'loading') : 'data'),
                child: switch (snap.data) {
                  null => switch (snap.error) {
                    final error? => RucFailure(error: error, onRetry: () => setState(() { _versions = _load(); })),
                    null => RucMessage.loading(),
                  },
                  [] => const RucMessage(text: '暂无版本记录'),
                  final list => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, v) in list.indexed)
                        RucGroupedItem(
                          key: ValueKey(v.number),
                          first: i == 0,
                          last: i == list.length - 1,
                          child: RucListRow(
                            title: '第 ${v.number} 版',
                            meta: [if (v.note.isNotEmpty) plainAnswer(v.note), format.format(v.at)].join('\n'),
                            badge: v.number == _current ? '当前' : null,
                            // 位置一直留着：转圈出现时说明不重新折行。
                            trailing: SizedBox.square(
                              dimension: 18,
                              child: RucSwitcher(
                                fast: true,
                                child: _restoring == v.number ? const RucSpinner() : const SizedBox.shrink(),
                              ),
                            ),
                            onTap: v.number == _current || _restoring != null ? null : () => _restore(v),
                          ),
                        ),
                      const SizedBox(height: Gap.xxl),
                    ],
                  ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
