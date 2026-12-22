/// Remi 回答里的应用卡：图标、名字、制作到哪了、「打开」。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../apps.dart';
import '../user_apps.dart';
import 'app_look.dart';
import 'build_job.dart';
import 'build_screen.dart';

class AppBuildView extends ConsumerWidget {
  const AppBuildView({super.key, required this.project, required this.name});

  final String project;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final job = ref.watch(buildJobsProvider).find(project);
    return ListenableBuilder(
      listenable: Listenable.merge([?job, UserApps.changes]),
      builder: (context, _) {
        final c = context.colors;
        final t = context.type;
        final installed = UserApps.byProject(project);
        final status = switch (job?.phase) {
          BuildPhase.working => '制作中',
          BuildPhase.asking => '等待回答',
          BuildPhase.ready => installed == null ? '待添加' : '待更新',
          BuildPhase.installed => '已添加',
          BuildPhase.idle => job?.error == null ? '已停止' : '出错',
          null => installed == null ? '未完成' : '已添加',
        };
        final title = job?.name ?? installed?.name ?? name;
        void open() {
          // 已添加且没在改：打开应用本身；其余进制作页。
          if (installed != null && (job == null || job.phase == BuildPhase.installed)) {
            unawaited(openMiniApp(context, installed));
          } else {
            unawaited(BuildScreen.open(context, ref, project));
          }
        }

        return Material(
          color: c.surface,
          shape: rucShape(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: open,
            child: Padding(
              padding: const EdgeInsets.all(Gap.m + 2),
              child: Row(
                spacing: Gap.m,
                children: [
                  MiniAppIcon(id: installed?.id ?? project, icon: job?.iconName ?? installed?.iconName),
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
                          child: Text(status, key: ValueKey(status), style: t.rowMeta),
                        ),
                      ],
                    ),
                  ),
                  MiniPillButton(label: '打开', height: 36, onTap: open),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
