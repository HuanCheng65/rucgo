import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/citations.dart';
import '../../agent/results.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import 'assistant_labels.dart';
import 'remi.dart';
import 'step_timeline.dart';
import 'trace_groups.dart';

/// 一次回答的过程：收起时是一行小字，展开是一条带图标的时间线。
///
/// 行首是一个 18 点的 [Remi]，跟着这一问的状态变：在想时是「想」，在查时是「做事」，
/// 答完是「完成」，有没查到的或这一问出错了是「出错」。用户停下的：行首换成一个灰色
/// 小方块，标题「已停止」。
///
/// 进行中：还没动手查时标题是「正在思考」，下面跟着显示模型最新想到的两行；查起来以
/// 后标题是「正在查阅」，后面跟着用了几秒，时间线自己展开，一步一步往下长，正在做的
/// 那一步上一道光从左往右扫过（[RucShimmerText]）。回答的正文一开始出字，时间线收起，
/// 不和正文抢地方。进行中点标题可以自己展开或收起，之后就按用户点的来。
///
/// 答完：标题写最要紧的一件事和一共用了几秒。有写操作（预约、提交）写写操作；否则读
/// 过学校网站的写「查阅 N 个来源」，N 是读过的不同网页数；再否则写第一个查询。有没
/// 查到的：整行用提醒色，末尾加「N 项没查到」。点这一行展开时间线。
///
/// 时间线见 [StepTimeline]。
class StepTrace extends StatefulWidget {
  const StepTrace({
    super.key,
    required this.trace,
    required this.status,
    this.started,
    this.elapsed,
    this.answering = false,
    this.citations,
    this.onRetry,
  });

  final List<TraceItem> trace;
  final ReplyStatus status;

  /// 这一问开始的时刻。进行中据此走秒；为空时不写秒数。
  final DateTime? started;

  /// 这一问一共用了多久，见 [ReplyTurn.elapsed]。为空时（旧回答）用想的时长。
  final Duration? elapsed;

  /// 回答的正文已经开始出字：进行中的时间线收起。
  final bool answering;

  /// 回答引用到的来源，时间线里读过的网页据此标号。
  final Citations? citations;

  /// 重取没查到的一步。为空（回答进行中）时不给重试。
  final void Function(String stepId)? onRetry;

  @override
  State<StepTrace> createState() => _StepTraceState();
}

/// 行首的 Remi。
const _remi = 18.0;

class _StepTraceState extends State<StepTrace> {
  /// 用户自己点过展开或收起：之后按用户的来，不再自动开合。
  bool? _manual;

  /// 最近一段思考的文字。想完收起的途中还显示它。
  String _lastThought = '';

  /// 进行中每秒走一次，标题上的秒数跟着变。
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _syncClock();
  }

  @override
  void didUpdateWidget(StepTrace old) {
    super.didUpdateWidget(old);
    _syncClock();
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  void _syncClock() {
    final ticking = widget.status == ReplyStatus.running && widget.started != null;
    if (ticking && _clock == null) {
      _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    } else if (!ticking) {
      _clock?.cancel();
      _clock = null;
    }
  }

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
    final failures = steps.fold(0, (n, s) => n + s.failures);
    final warn = !running && !stopped && failures > 0;
    final style = t.rowMeta.copyWith(color: warn ? c.warning : c.textSecondary);
    // 还没动手查：只有思考的预览，没有时间线。
    final looking = running && steps.isNotEmpty;

    final String label;
    final int? seconds;
    if (stopped) {
      label = l10n.assistantStopped;
      seconds = null;
    } else if (running) {
      label = looking ? l10n.assistantTraceLooking : l10n.assistantThinking;
      seconds = switch (widget.started) {
        final DateTime from when looking => DateTime.now().difference(from).inSeconds,
        _ => null,
      };
    } else if (steps.isEmpty) {
      // 只想了、没动手查：写想了几秒。
      label = trace.any((i) => i is ThoughtItem) ? l10n.assistantThoughtFor(traceSeconds(_thoughtTime(trace))) : '';
      seconds = null;
    } else {
      label = [
        ?traceHeadline(l10n, steps),
        if (failures > 0) l10n.assistantStepsMissing(failures),
      ].join(' · ');
      final total = widget.elapsed ?? _thoughtTime(trace);
      seconds = total == Duration.zero ? null : traceSeconds(total);
    }

    final Widget lead;
    if (stopped) {
      // 小方块与停止键上那一块是同一个意思。
      lead = Center(
        key: const ValueKey('stopped'),
        child: Container(
          width: 8,
          height: 8,
          decoration: ShapeDecoration(color: c.textTertiary, shape: rucShape(Radii.mark / 2)),
        ),
      );
    } else {
      // 想、查、答完、出错都是同一个 Remi，换的只是它的状态：从做事到完成那一下弹、
      // 从想到做事的变形都接得上。
      lead = Remi(
        key: const ValueKey('remi'),
        size: _remi,
        mood: switch (widget.status) {
          ReplyStatus.running when thinking != null || pending.isEmpty => RemiMood.thinking,
          ReplyStatus.running => RemiMood.working,
          ReplyStatus.failed => RemiMood.error,
          _ when warn => RemiMood.error,
          _ => RemiMood.done,
        },
      );
    }

    final auto = running && looking && !widget.answering;
    final open = trace.isNotEmpty && (_manual ?? auto) && (running ? looking : true);
    // 进行中还没动手查时没有东西可展开；别的时候有过程就能点。
    final expandable = trace.isNotEmpty && (!running || looking);
    final secondsText = seconds == null || seconds == 0 ? null : l10n.assistantTraceSeconds(seconds);

    final head = Row(
      children: [
        SizedBox.square(
          dimension: traceLead,
          child: Center(child: RucSwitcher(scale: true, alignment: Alignment.center, child: lead)),
        ),
        const SizedBox(width: traceGap),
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
        // 秒数单独排：每秒变一次，不跟着标题淡入淡出。
        if (secondsText != null)
          Text(
            ' · $secondsText',
            style: (running ? t.rowMeta.copyWith(color: c.textTertiary) : style)
                .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        const SizedBox(width: Gap.xs),
        AnimatedOpacity(
          opacity: expandable ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedRotation(
            turns: open ? 0.25 : 0,
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            child: Icon(Icons.chevron_right_rounded, size: 14, color: warn ? c.warning : c.textTertiary),
          ),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: expandable,
          expanded: expandable ? open : null,
          child: InkWell(
            onTap: expandable ? () => setState(() => _manual = !open) : null,
            customBorder: rucShape(Radii.inner),
            child: ConstrainedBox(
              // 能点的东西点击区不小于 44 高。
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(alignment: AlignmentDirectional.centerStart, child: head),
            ),
          ),
        ),
        // 还没动手查、在想的时候，标题下面跟着显示最新的两行，想完收起。
        RucExpand(
          open: thinking != null && !looking,
          builder: (context) => Padding(
            padding: const EdgeInsetsDirectional.only(start: traceLead + traceGap, bottom: Gap.xs),
            child: ThoughtTail(_lastThought, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
        ),
        RucExpand(
          open: open,
          // 撑满整行：展开区外面是一层放宽了约束的对齐，不撑满就缩到中间去了。
          builder: (context) => StepTimeline(trace: trace, running: running, citations: widget.citations, onRetry: widget.onRetry),
        ),
      ],
    );
  }

  static Duration _thoughtTime(List<TraceItem> trace) =>
      trace.whereType<ThoughtItem>().fold(Duration.zero, (sum, t) => sum + (t.elapsed ?? Duration.zero));
}

/// 答完以后过程行标题上写的那件事。对话记录里存的也是这一句。
String? traceHeadline(L10n l10n, List<StepView> steps) {
  final first = headlineStep(steps);
  if (first == null) return null;
  final reads = _readCount(steps);
  // 改了东西、记下了一条的，写那一件；只是查的，读过网页就写读了几个来源。
  final acted = writesTo(first.topic) || first.topic is MemorySaveTopic;
  if (reads > 0 && !acted) return l10n.assistantTraceRead(reads);
  return headlineLabel(l10n, first);
}

/// 读到了的学校网页有几个（同一页读了几次算一个）。
int _readCount(List<StepView> steps) => {
      for (final s in steps)
        if (s.topic is CampusReadTopic && s.run?.output != null) readId(s) ?? s.id,
    }.length;
