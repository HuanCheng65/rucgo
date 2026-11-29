import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import 'assistant_labels.dart';

/// 一次回答里工具做了什么，压成一行小字。
///
/// 进行中：转圈（晚一点才出现）加「正在……」，换步时原地淡入淡出。全部做完：转圈
/// 换成一个勾，从 0.92 长出来，文字换成这次查了什么。点这一行展开每一步与它的结果
/// 摘要。界面上不出现函数名与 JSON。
class StepTrace extends StatefulWidget {
  const StepTrace({super.key, required this.steps, required this.thinking});

  final List<StepView> steps;

  /// 还没有任何一步、模型也还没开口：显示「正在思考」。
  final bool thinking;

  @override
  State<StepTrace> createState() => _StepTraceState();
}

/// 行首那个转圈、勾占的方块。
const _lead = 16.0;

class _StepTraceState extends State<StepTrace> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final steps = widget.steps;
    final pending = steps.where((s) => s.run == null).toList();
    final done = steps.isNotEmpty && pending.isEmpty;
    final label = steps.isEmpty
        ? l10n.assistantThinking
        : done
            ? {for (final s in steps) stepDone(l10n, s.topic)}.join('、')
            : stepRunning(l10n, pending.last.topic);
    final style = t.rowMeta.copyWith(color: c.textSecondary);

    final head = Row(
      children: [
        SizedBox.square(
          dimension: _lead,
          child: RucSwitcher(
            scale: true,
            alignment: Alignment.center,
            child: done
                ? Icon(Icons.check_rounded, key: const ValueKey('done'), size: _lead, color: c.positive)
                : RucDelayedSpinner(
                    key: const ValueKey('busy'),
                    size: 14,
                    color: c.textSecondary,
                    delay: const Duration(milliseconds: 200),
                  ),
          ),
        ),
        const SizedBox(width: Gap.s),
        Flexible(
          child: RucSwitcher(
            alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
            child: Text(label, key: ValueKey(label), style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        const SizedBox(width: Gap.s),
        // 做完了才能展开，箭头随勾一起淡入。
        AnimatedOpacity(
          opacity: done ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedRotation(
            turns: _open ? 0.25 : 0,
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            child: Icon(Icons.chevron_right_rounded, size: 14, color: c.textTertiary),
          ),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: done,
          expanded: done ? _open : null,
          child: InkWell(
            onTap: done ? () => setState(() => _open = !_open) : null,
            customBorder: rucShape(Radii.inner),
            child: ConstrainedBox(
              // 能点的东西点击区不小于 44 高。
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(alignment: AlignmentDirectional.centerStart, child: head),
            ),
          ),
        ),
        RucExpand(
          open: _open && done,
          // 撑满整行：展开区外面是一层放宽了约束的对齐，不撑满就缩到中间去了。
          builder: (context) => Stack(
            children: [
              // 左边一条细竖线，对着上面那个勾的中线，把这几步串成同一次回答的过程。
              PositionedDirectional(
                start: (_lead - 1.5) / 2,
                top: Gap.s + 2,
                bottom: Gap.s + 2,
                width: 1.5,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: c.border, borderRadius: BorderRadius.circular(1)),
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsetsDirectional.only(start: _lead + Gap.s, top: Gap.s, bottom: Gap.xs),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, s) in steps.indexed)
                      Padding(
                        padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.s),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 模型调这一步之前说的那句话，排在这一步前面，不折叠。
                            if (s.note case final String note)
                              Padding(
                                padding: const EdgeInsets.only(bottom: Gap.xs),
                                child: Text(note, style: style),
                              ),
                            Text(stepDone(l10n, s.topic), style: t.rowMeta.copyWith(color: c.textPrimary)),
                            if (stepSummary(l10n, s) case final String summary)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(summary, style: style),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
