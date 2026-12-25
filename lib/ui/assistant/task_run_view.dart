import 'package:flutter/material.dart';

import '../../agent/results.dart';
import '../../agent/tasks/task_log.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../format.dart';
import 'result_cards.dart';
import 'streaming_text.dart';

/// 任务对话里后台检查的一次（原型第 3、4 屏）：居中一行「时刻 · 自动任务」，过程行
/// （办成的打勾、拦下的警示色圆点，点开看几步；超出授权的那步以警示色写原因），一段话，
/// 一张卡。
class TaskRunView extends StatefulWidget {
  const TaskRunView({super.key, required this.entry, required this.cards});

  final TaskRunEntry entry;
  final List<AssistantCard> cards;

  @override
  State<TaskRunView> createState() => _TaskRunViewState();
}

class _TaskRunViewState extends State<TaskRunView> {
  /// 拦下的默认展开：原因要一眼看到。
  late bool _open = !widget.entry.ok;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final e = widget.entry;
    final steps = e.steps;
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
        for (final card in widget.cards) ...[
          const SizedBox(height: Gap.m),
          ResultCard(card: card),
        ],
      ],
    );
  }
}
