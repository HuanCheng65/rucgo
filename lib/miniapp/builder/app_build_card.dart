/// Remi 回答里的应用卡：图标、名字、制作到哪了、「打开」。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../agent/agents.dart';
import '../../agent/tasks/task.dart' show UserWords;
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart' show assistantChatProvider;
import '../../state/child_now.dart';
import '../../ui/assistant/child_looks.dart';
import '../apps.dart';
import '../user_apps.dart';
import 'app_look.dart';
import 'build_job.dart';
import 'build_screen.dart';

const buildLook = ChildLook(
  kind: buildKind,
  header: _header,
  open: _open,
  card: _card,
  latestOnly: true,
  link: _link,
  now: _now,
);

String _header(L10n l10n, String name, String time) => l10n.childBuild(name, time);

void _open(BuildContext context, WidgetRef ref, ChildPart part) => unawaited(BuildScreen.open(context, ref, part.id));

Widget _card(ChildPart part) => Padding(
  padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
  child: AppBuildView(project: part.id, name: part.name, inChat: true),
);

Widget _link(ChildPart part) => AppBuildView(project: part.id, name: part.name);

ProviderListenable<ChildNow?> _now(String id) => _nowProvider(id);

final _nowProvider = Provider.autoDispose.family<ChildNow?, String>((ref, id) {
  final job = ref.watch(buildJobsProvider).find(id);
  if (job == null) return null;
  void changed() => ref.invalidateSelf();
  job.addListener(changed);
  ref.onDispose(() => job.removeListener(changed));
  return switch (job.phase) {
    BuildPhase.working => const ChildNow(ChildStage.working),
    BuildPhase.asking => const ChildNow(ChildStage.asking),
    BuildPhase.ready || BuildPhase.installed => const ChildNow(ChildStage.done),
    BuildPhase.idle => ChildNow(job.error == null ? ChildStage.stopped : ChildStage.failed),
  };
}, name: 'buildNow');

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
        void open([String? action]) {
          // 已添加且没在改：打开应用本身；其余进制作页。
          if (installed != null && (job == null || job.phase == BuildPhase.installed)) {
            unawaited(openMiniApp(context, installed));
          } else {
            unawaited(BuildScreen.open(context, ref, project, action: action));
          }
        }

        return ChildProgressCard(
          icon: MiniAppIcon(id: installed?.id ?? job?.iconId ?? project, icon: job?.iconName ?? installed?.iconName),
          name: job?.name ?? installed?.name ?? widget.name,
          status: status,
          working: widget.inChat && phase == BuildPhase.working,
          done: widget.inChat && status == '已添加',
          onTap: open,
          trailing: widget.inChat ? null : MiniPillButton(label: '打开', height: 36, onTap: open),
          actions: [
            if (widget.inChat && stopped)
              RucButton(
                label: '继续',
                primary: true,
                onPressed: () {
                  final now = DateTime.now();
                  unawaited(job.deliver(AgentMessage(from: AgentAddress.main, to: '', at: now, words: UserWords(text: '继续', at: now)), onSeen: () {}));
                },
              )
            else if (widget.inChat && phase == BuildPhase.ready) ...[
              RucButton(label: '预览', muted: true, onPressed: () => open('preview')),
              RucButton(
                label: installed == null ? '添加' : '更新',
                primary: true,
                busy: _adding,
                onPressed: _adding ? null : () => unawaited(_add(job!)),
              ),
            ],
          ],
        );
      },
    );
  }
}
