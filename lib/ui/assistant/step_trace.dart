import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import 'assistant_labels.dart';

/// 一次回答的过程，压成一行小字。
///
/// 进行中：这一步的说法上一道光从左往右扫过（[RucShimmerText]），换步时原地淡入淡
/// 出；模型在想的时候，标题下面跟着显示它最新想到的两行，想完收起。答完以后：行首
/// 换成一个勾，从 0.92 长出来，标题写这次想了多久和最要紧的一个动作（有写操作取写
/// 操作，否则取第一个查询），不把每一步都拼上。有没查到的：勾换成提醒色的圆圈感叹
/// 号，整行用提醒色，末尾加「N 项没查到」。用户停下的：行首一个灰色小方块，标题
/// 「已停止」。点这一行展开时间线：思考、模型调工具前说的话、每一步与它的结果摘要，
/// 按发生的先后。界面上不出现函数名与 JSON。
class StepTrace extends StatefulWidget {
  const StepTrace({super.key, required this.trace, required this.status});

  final List<TraceItem> trace;
  final ReplyStatus status;

  @override
  State<StepTrace> createState() => _StepTraceState();
}

/// 行首那个勾、方块占的方块。
const _lead = 16.0;

/// 时间线与思考预览的正文从这里开始，与标题文字对齐。
const _indent = _lead + Gap.s;

class _StepTraceState extends State<StepTrace> {
  bool _open = false;

  /// 最近一段思考的文字。想完收起的途中还显示它。
  String _lastThought = '';

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final trace = widget.trace;
    final steps = trace.whereType<StepView>().toList();
    final pending = steps.where((s) => s.run == null).toList();
    final thinking = switch (trace.lastOrNull) {
      final ThoughtItem t when t.open => t,
      _ => null,
    };
    if (thinking != null) _lastThought = thinking.text;
    final running = widget.status == ReplyStatus.running;
    final stopped = widget.status == ReplyStatus.stopped;
    // 停在一处了：这一问结束了，或者答到一半、此刻没有在想也没有在查的。这时才能展开。
    final settled = !running || (trace.isNotEmpty && thinking == null && pending.isEmpty);
    final failures = steps.fold(0, (n, s) => n + s.failures);
    final warn = !running && !stopped && failures > 0;
    final style = t.rowMeta.copyWith(color: warn ? c.warning : c.textSecondary);

    final String label;
    if (stopped) {
      label = l10n.assistantStopped;
    } else if (running) {
      label = thinking != null || pending.isEmpty ? l10n.assistantThinking : stepDone(l10n, pending.last.topic);
    } else {
      final thoughts = trace.whereType<ThoughtItem>().toList();
      final ms = thoughts.fold(Duration.zero, (sum, t) => sum + (t.elapsed ?? Duration.zero)).inMilliseconds;
      label = [
        // 不足一秒也写 1 秒：写 0 秒像是没想。
        if (thoughts.isNotEmpty) l10n.assistantThoughtFor(ms < 1000 ? 1 : (ms / 1000).round()),
        if (headlineStep(steps) case final StepView s) stepDone(l10n, s.topic),
        if (failures > 0) l10n.assistantStepsMissing(failures),
      ].join(' · ');
    }

    final Widget lead;
    if (running) {
      lead = const SizedBox.shrink(key: ValueKey('busy'));
    } else if (stopped) {
      // 小方块与停止键上那一块是同一个意思。
      lead = Center(
        key: const ValueKey('stopped'),
        child: Container(
          width: 8,
          height: 8,
          decoration: ShapeDecoration(color: c.textTertiary, shape: rucShape(Radii.mark / 2)),
        ),
      );
    } else if (warn) {
      lead = Icon(Icons.error_outline_rounded, key: const ValueKey('warn'), size: _lead, color: c.warning);
    } else {
      lead = Icon(Icons.check_rounded, key: const ValueKey('done'), size: _lead, color: c.positive);
    }

    final head = Row(
      children: [
        SizedBox.square(
          dimension: _lead,
          child: RucSwitcher(scale: true, alignment: Alignment.center, child: lead),
        ),
        const SizedBox(width: Gap.s),
        Flexible(
          child: RucSwitcher(
            alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
            child: running
                ? RucShimmerText(
                    label,
                    key: ValueKey(label),
                    style: t.rowMeta,
                    base: c.textTertiary,
                    highlight: c.textPrimary,
                  )
                : Text(label, key: ValueKey(label), style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        const SizedBox(width: Gap.s),
        // 停下来了才能展开，箭头随勾一起淡入。
        AnimatedOpacity(
          opacity: settled && trace.isNotEmpty ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedRotation(
            turns: _open ? 0.25 : 0,
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            child: Icon(Icons.chevron_right_rounded, size: 14, color: warn ? c.warning : c.textTertiary),
          ),
        ),
      ],
    );
    final expandable = settled && trace.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: expandable,
          expanded: expandable ? _open : null,
          child: InkWell(
            onTap: expandable ? () => setState(() => _open = !_open) : null,
            customBorder: rucShape(Radii.inner),
            child: ConstrainedBox(
              // 能点的东西点击区不小于 44 高。
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(alignment: AlignmentDirectional.centerStart, child: head),
            ),
          ),
        ),
        // 想的时候跟着显示最新的两行，想完收起。
        RucExpand(
          open: thinking != null,
          builder: (context) => Padding(
            padding: const EdgeInsetsDirectional.only(start: _indent, bottom: Gap.xs),
            child: _ThoughtTail(_lastThought, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
        ),
        RucExpand(
          open: _open && expandable,
          // 撑满整行：展开区外面是一层放宽了约束的对齐，不撑满就缩到中间去了。
          builder: (context) => Stack(
            children: [
              // 左边一条细竖线，对着上面那个勾的中线，把这几条串成同一次回答的过程。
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
                padding: const EdgeInsetsDirectional.only(start: _indent, top: Gap.s, bottom: Gap.xs),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, item) in trace.indexed)
                      Padding(
                        padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.s),
                        child: switch (item) {
                          ThoughtItem(:final text) => _Thought(text: text),
                          NoteItem(:final text) => Text(text, style: t.rowMeta.copyWith(color: c.textSecondary)),
                          ActionItem(:final kind) => Text(
                              actionDone(l10n, kind),
                              style: t.rowMeta.copyWith(color: c.textPrimary),
                            ),
                          final StepView s => Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  stepDone(l10n, s.topic),
                                  style: t.rowMeta.copyWith(color: s.failed ? c.warning : c.textPrimary),
                                ),
                                if (s.failed ? stepFailure(l10n, s) : stepSummary(l10n, s) case final String meta)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      meta,
                                      style: t.rowMeta.copyWith(color: s.failed ? c.warning : c.textSecondary),
                                    ),
                                  ),
                              ],
                            ),
                        },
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

/// 时间线里的一段思考：上面一行小字「思考」，下面正文，默认最多三行，点一下看全文。
class _Thought extends StatefulWidget {
  const _Thought({required this.text});

  final String text;

  @override
  State<_Thought> createState() => _ThoughtState();
}

class _ThoughtState extends State<_Thought> {
  bool _full = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Semantics(
      button: true,
      expanded: _full,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _full = !_full),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.assistantThoughtLabel, style: t.badge.copyWith(color: c.textTertiary)),
            const SizedBox(height: 2),
            AnimatedSize(
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              alignment: Alignment.topCenter,
              child: Text(
                widget.text.trim(),
                style: t.rowMeta.copyWith(color: c.textSecondary),
                maxLines: _full ? null : 3,
                overflow: _full ? TextOverflow.visible : TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 正在想的那段的最后两行：文字贴着下沿排，新想到的从下面冒出来，旧的从上沿裁掉。
class _ThoughtTail extends StatelessWidget {
  const _ThoughtTail(this.text, {required this.style});

  final String text;
  final TextStyle style;

  /// 只排最后这么多字：再往前的反正裁掉了，不必每来一个字都重排整段。
  static const _tail = 240;

  @override
  Widget build(BuildContext context) {
    // 换行压成空格：预览是连着读的两行，空行会把它们隔开。
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final shown = flat.length > _tail ? flat.substring(flat.length - _tail) : flat;
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: shown, style: style),
          textDirection: Directionality.of(context),
          textScaler: scaler,
        )..layout(maxWidth: constraints.maxWidth);
        final lines = painter.computeLineMetrics();
        painter.dispose();
        final height = lines.take(2).fold(0.0, (sum, l) => sum + l.height);
        return SizedBox(
          width: double.infinity,
          height: height,
          child: ClipRect(
            child: OverflowBox(
              alignment: AlignmentDirectional.bottomStart,
              maxHeight: double.infinity,
              child: Text(shown, style: style),
            ),
          ),
        );
      },
    );
  }
}
