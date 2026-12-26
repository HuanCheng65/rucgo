import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/results.dart';
import '../../agent/tasks/task.dart' show AgentTask;
import '../../agent/tasks/task_log.dart';
import '../../agent/tasks/task_result.dart' show TaskResult;
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/tasks.dart';
import '../format.dart';
import '../today/tiles/tile_specs.dart' show TodayNav;
import 'chat/made_file.dart';
import 'result_cards.dart';
import 'result_page.dart';
import 'spawned_page.dart' show resultRow;
import 'streaming_text.dart';

/// 任务对话里后台检查的一次（原型第 3、4 屏）：居中一行「时刻 · 自动任务」，过程行
/// （办成的打勾、拦下的警示色圆点，点开看几步；超出授权的那步以警示色写原因），一段话，
/// 一张卡。
class TaskRunView extends ConsumerStatefulWidget {
  const TaskRunView({
    super.key,
    required this.task,
    required this.entry,
    required this.cards,
    required this.fileAt,
    required this.nav,
  });

  final AgentTask task;
  final TaskRunEntry entry;
  final List<AssistantCard> cards;
  final File? Function(String path) fileAt;
  final TodayNav nav;

  @override
  ConsumerState<TaskRunView> createState() => _TaskRunViewState();
}

class _TaskRunViewState extends ConsumerState<TaskRunView> {
  /// 拦下的默认展开：原因要一眼看到。
  late bool _open = !widget.entry.ok;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final e = widget.entry;
    final steps = e.steps;
    final results = ref.watch(taskResultsProvider(widget.task.id)).value;
    // 结果和文件都只留最近改过的那一次。
    final docs = [for (final d in results?.docs ?? const <TaskResult>[]) if (d.run == e.at) d];
    final files = [for (final path in e.files) ?widget.fileAt(path)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.taskRunMeta(formatMomentShort(l10n, e.at)),
          textAlign: TextAlign.center,
          style: t.rowMeta.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: Gap.m),
        InkWell(
          onTap: steps.isEmpty ? null : () => setState(() => _open = !_open),
          child: SizedBox(
            height: 28,
            child: Row(
              children: [
                if (e.ok)
                  Icon(Icons.check_rounded, size: 16, color: c.positive)
                else
                  SizedBox(
                    width: 16,
                    child: Center(
                      child: Container(width: 8, height: 8, decoration: BoxDecoration(color: c.warning, shape: BoxShape.circle)),
                    ),
                  ),
                const SizedBox(width: Gap.s),
                Flexible(child: Text(e.headline, style: t.rowMeta.copyWith(color: c.textSecondary))),
                if (steps.isNotEmpty)
                  AnimatedRotation(
                    turns: _open ? 0.25 : 0,
                    duration: Motion.of(context, Motion.enter),
                    child: Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
                  ),
              ],
            ),
          ),
        ),
        RucExpand(
          open: _open && steps.isNotEmpty,
          builder: (context) => Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl + 2, Gap.s, 0, Gap.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final s in steps)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Gap.s),
                    child: s.denied == null
                        ? Text(s.text, style: t.rowMeta.copyWith(color: c.textPrimary))
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.text, style: t.rowMeta.copyWith(color: c.textPrimary)),
                              Text(s.denied!, style: t.rowMeta.copyWith(color: c.warning)),
                            ],
                          ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: Gap.s),
        if (e.text.isNotEmpty) StreamingText(text: e.text, streaming: false, style: t.body.copyWith(color: c.textPrimary)),
        if (docs.length + files.length > 0) ...[
          const SizedBox(height: Gap.m),
          MadeFiles(
            files,
            docs: [
              for (final d in docs)
                resultRow(
                  d.text,
                  name: widget.task.name,
                  open: (row) => unawaited(
                    ResultPage.open(row, id: widget.task.id, name: widget.task.name, nav: widget.nav, path: d.path, fromTask: true),
                  ),
                ),
            ],
          ),
        ],
        for (final card in widget.cards) ...[
          const SizedBox(height: Gap.m),
          ResultCard(card: card),
        ],
      ],
    );
  }
}
