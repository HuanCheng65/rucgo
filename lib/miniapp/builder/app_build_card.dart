/// Remi 回答里的应用卡：图标、名字、制作到哪了、「打开」。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/tasks/task.dart' show UserWords;
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../state/assistant.dart' show assistantChatProvider;
import '../apps.dart';
import '../user_apps.dart';
import 'app_look.dart';
import 'build_job.dart';
import 'build_screen.dart';

class AppBuildView extends ConsumerStatefulWidget {
  const AppBuildView({super.key, required this.project, required this.name, this.inChat = false});

  final String project;
  final String name;

  /// 在一段式的主对话里：预览、添加、继续都在卡片上，不必先进制作页。
  final bool inChat;

  @override
  ConsumerState<AppBuildView> createState() => _AppBuildViewState();
}

class _AppBuildViewState extends ConsumerState<AppBuildView> {
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    if (widget.inChat) unawaited(_restore());
  }

  /// App 重开过：没添加的那次制作还停在哪一步，从项目里读回来。
  Future<void> _restore() async {
    final jobs = ref.read(buildJobsProvider);
    if (jobs.find(widget.project) != null || UserApps.byProject(widget.project) != null) return;
    if (!await UserApps.hasProject(widget.project)) return;
    await jobs.open(widget.project);
    if (mounted) setState(() {});
  }

  Future<void> _add(BuildJob job) async {
    setState(() => _adding = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final plan = await job.plan();
      if (!mounted) return;
      final updating = job.installed != null;
      if (!updating && await confirmInstall(context, plan, name: job.name) != true) return;
      final app = await job.install(plan);
      ref.read(assistantChatProvider.notifier).note('用户${updating ? '更新' : '添加'}了应用「${app.name}」。');
    } on Object catch (e) {
      messenger.showRucSnackBar(buildErrorText(e));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.project;
    final job = ref.watch(buildJobsProvider).find(project);
    return ListenableBuilder(
      listenable: Listenable.merge([?job, UserApps.changes]),
      builder: (context, _) {
        final c = context.colors;
        final t = context.type;
        final installed = UserApps.byProject(project);
        final phase = job?.phase;
        final stopped = phase == BuildPhase.idle && (job!.error != null || job.items.isNotEmpty);
        final status = switch (phase) {
          BuildPhase.working => '制作中',
          BuildPhase.asking => '等待回答',
          BuildPhase.ready => installed == null ? '待添加' : '待更新',
          BuildPhase.installed => '已添加',
          BuildPhase.idle => job?.error == null || widget.inChat ? '已停止' : '出错',
          null => installed == null ? '未完成' : '已添加',
        };
        final title = job?.name ?? installed?.name ?? widget.name;
        void open([String? action]) {
          // 已添加且没在改：打开应用本身；其余进制作页。
          if (installed != null && (job == null || job.phase == BuildPhase.installed)) {
            unawaited(openMiniApp(context, installed));
          } else {
            unawaited(BuildScreen.open(context, ref, project, action: action));
          }
        }

        final style = t.rowMeta.copyWith(color: status == '已添加' && widget.inChat ? c.positive : null);
        return Material(
          color: c.surface,
          shape: rucShape(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: open,
                child: Padding(
                  padding: const EdgeInsets.all(Gap.m + 2),
                  child: Row(
                    spacing: Gap.m,
                    children: [
                      MiniAppIcon(id: installed?.id ?? job?.iconId ?? project, icon: job?.iconName ?? installed?.iconName),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 2,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.rowTitle.copyWith(fontWeight: FontWeight.w600),
                            ),
                            RucSwitcher(
                              fast: true,
                              alignment: Alignment.centerLeft,
                              child: widget.inChat && phase == BuildPhase.working
                                  ? RucShimmerText(
                                      key: ValueKey(status),
                                      status,
                                      style: t.rowMeta,
                                      base: c.textTertiary,
                                      highlight: c.textPrimary,
                                    )
                                  : Text(status, key: ValueKey(status), style: style),
                            ),
                          ],
                        ),
                      ),
                      if (!widget.inChat) MiniPillButton(label: '打开', height: 36, onTap: open),
                    ],
                  ),
                ),
              ),
              if (widget.inChat)
                RucExpand(
                  open: phase == BuildPhase.ready || stopped,
                  builder: (context) => Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.m + 2, 0, Gap.m + 2, Gap.m + 2),
                    child: Row(
                      spacing: Gap.s,
                      children: stopped
                          ? [
                              Expanded(
                                child: RucButton(
                                  label: '继续',
                                  primary: true,
                                  onPressed: () => unawaited(job.tell(UserWords(text: '继续', at: DateTime.now()))),
                                ),
                              ),
                            ]
                          : [
                              Expanded(child: RucButton(label: '预览', muted: true, onPressed: () => open('preview'))),
                              Expanded(
                                child: RucButton(
                                  label: installed == null ? '添加' : '更新',
                                  primary: true,
                                  busy: _adding,
                                  onPressed: _adding || job == null ? null : () => unawaited(_add(job)),
                                ),
                              ),
                            ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
