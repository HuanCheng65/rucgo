import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/authorization.dart' show AuthNote;
import '../../agent/campus/session.dart';
import '../../agent/citations.dart';
import '../../agent/results.dart';
import '../../agent/views.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../python/python.dart';
import 'assistant_labels.dart';
import 'citation_views.dart';
import 'remi.dart';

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
/// 时间线按发生的先后，一条一个图标：思考是灯泡，正文开头那句话是对话气泡，搜索是
/// 放大镜（下面挂前三条结果和「其余 N 条」），读网页是文章（附件是文件），其余的步
/// 骤各有各的图标。回答里引用到的网页带上它的来源号，与正文里的角标对得上。界面上不
/// 出现函数名与 JSON。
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

/// 行首的 Remi、停下时的小方块与时间线的图标占的宽。
const _lead = 18.0;

/// 时间线与思考预览的正文从这里开始，与标题文字对齐。
const _indent = _lead + Gap.s;

/// 一行小字的高（rowMeta 13 × 1.3）：图标在这一行里居中。
const _line = 17.0;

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
      label = trace.any((i) => i is ThoughtItem) ? l10n.assistantThoughtFor(_seconds(_thoughtTime(trace))) : '';
      seconds = null;
    } else {
      label = [
        ?traceHeadline(l10n, steps),
        if (failures > 0) l10n.assistantStepsMissing(failures),
      ].join(' · ');
      final total = widget.elapsed ?? _thoughtTime(trace);
      seconds = total == Duration.zero ? null : _seconds(total);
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
        size: _lead,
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
            padding: const EdgeInsetsDirectional.only(start: _indent, bottom: Gap.xs),
            child: _ThoughtTail(_lastThought, style: t.rowMeta.copyWith(color: c.textTertiary)),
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

  /// 不足一秒也写 1 秒：写 0 秒像是什么都没做。
  static int _seconds(Duration d) => d.inMilliseconds < 1000 ? 1 : (d.inMilliseconds / 1000).round();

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

/// 读到了的网页有几个（同一页读了几次算一个）。
int _readCount(List<StepView> steps) => {
      for (final s in steps)
        if (s.topic is CampusReadTopic && s.run?.output != null) _readId(s) ?? s.id,
    }.length;

/// 读网页那一步读的是哪个编号（工具结果里的 `id`）。
String? _readId(StepView step) => switch (step.run?.output?.data) {
      {'id': final String id} => id,
      _ => null,
    };

/// 展开后的时间线：左边一列图标串在一条细竖线上，右边是每一条的内容。
/// 过程的时间线，见 [StepTrace]。
class StepTimeline extends StatelessWidget {
  const StepTimeline({super.key, required this.trace, required this.running, required this.citations, required this.onRetry});

  final List<TraceItem> trace;
  final bool running;
  final Citations? citations;
  final void Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Stack(
      children: [
        // 一条细竖线，对着行首 Remi 的中线，把这几条串成同一次回答的过程。图标盖在
        // 线上，线在图标处断开。
        PositionedDirectional(
          start: (_lead - 1.5) / 2,
          top: Gap.s + _line / 2,
          bottom: Gap.s,
          width: 1.5,
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.border, borderRadius: BorderRadius.circular(1)),
          ),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, item) in trace.indexed)
                Padding(
                  // run_code 里调的工具挂在那段代码下面：缩进到它的文字处，间距也收紧。
                  padding: _isInner(item)
                      ? const EdgeInsetsDirectional.only(top: Gap.s, start: _lead + Gap.s)
                      : EdgeInsets.only(top: i == 0 ? 0 : Gap.m),
                  child: _Entry(item: item, running: running, citations: citations, onRetry: onRetry),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// run_code 里调的一次工具（编号是「那段代码的编号~第几次」，见 `ToolBox`）。
bool _isInner(TraceItem item) => item is StepView && item.id.contains('~');

/// 时间线的一条：图标与内容。
class _Entry extends StatelessWidget {
  const _Entry({required this.item, required this.running, required this.citations, required this.onRetry});

  final TraceItem item;
  final bool running;
  final Citations? citations;
  final void Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final (IconData icon, Widget body) = switch (item) {
      ThoughtItem(:final text, :final open) => (
          Icons.lightbulb_outline_rounded,
          open
              ? _ThoughtTail(hideComponentTags(text), style: t.rowMeta.copyWith(color: c.textTertiary))
              : _Folded(text: hideComponentTags(text).trim(), style: t.rowMeta.copyWith(color: c.textTertiary)),
        ),
      NoteItem(:final text) => (
          Icons.chat_bubble_outline_rounded,
          _Folded(text: hideComponentTags(text).trim(), style: t.rowMeta.copyWith(color: c.textSecondary)),
        ),
      ActionItem(:final kind) => (
          Icons.touch_app_outlined,
          Text(actionDone(l10n, kind), style: t.rowMeta.copyWith(color: c.textPrimary)),
        ),
      final StepView s => (
          _icon(s),
          _StepBody(
            step: s,
            live: running && s.run == null,
            citations: citations,
            onRetry: running || !s.failed || !s.retryable || onRetry == null ? null : () => onRetry!(s.id),
          ),
        ),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: _lead,
          height: _line,
          child: Center(
            child: DecoratedBox(
              // 盖住后面的竖线。
              decoration: BoxDecoration(color: Theme.of(context).scaffoldBackgroundColor),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Icon(icon, size: 14, color: c.textTertiary),
              ),
            ),
          ),
        ),
        const SizedBox(width: Gap.s),
        Expanded(child: body),
      ],
    );
  }

  static IconData _icon(StepView step) => switch (step.topic) {
        CampusSearchTopic() || WebSearchTopic() => Icons.search_rounded,
        CampusImageTopic() => Icons.image_outlined,
        CampusReadTopic(download: true) => Icons.description_outlined,
        CampusReadTopic() => switch (step.run?.output?.items[_readId(step)]) {
            PageItem(page: CampusPage(attachment: true)) => Icons.description_outlined,
            _ => Icons.article_outlined,
          },
        DayTopic() => Icons.calendar_today_outlined,
        TodosTopic() || AgendaChangeTopic() => Icons.check_circle_outline_rounded,
        GradesTopic() => Icons.school_outlined,
        ExamsTopic() => Icons.edit_calendar_outlined,
        CardTopic() => Icons.credit_card_rounded,
        CreditProgressTopic() => Icons.donut_large_rounded,
        CourseWorkTopic() => Icons.assignment_outlined,
        CourseSearchTopic() => Icons.manage_search_rounded,
        FinanceTopic() => Icons.payments_outlined,
        CrowdTopic() => Icons.groups_outlined,
        PlaceSearchTopic() => Icons.place_outlined,
        RouteTopic() => Icons.directions_outlined,
        WeatherTopic() => Icons.wb_cloudy_outlined,
        PlaceSaveTopic() => Icons.bookmark_add_outlined,
        BuildAppTopic() => Icons.grid_view_rounded,
        SpawnTopic() => Icons.play_circle_outline_rounded,
        PassOnTopic() || TellMainTopic() => Icons.reply_rounded,
        FileTopic(action: FileAction.bash) => Icons.terminal_rounded,
        FileTopic() => Icons.description_outlined,
        ExternalTopic() => Icons.extension_outlined,
        AppTopic() => Icons.widgets_outlined,
        CodeTopic() => Icons.code_rounded,
        FindToolsTopic() => Icons.travel_explore_rounded,
        ActivitySearchTopic() || ActivityDetailTopic() || ActivityJoinTopic() => Icons.local_activity_outlined,
        VisitorBookTopic() => Icons.badge_outlined,
        CardLossTopic() => Icons.credit_card_off_outlined,
        EvaluationFillTopic() || EvaluationSubmitTopic() => Icons.rate_review_outlined,
        TaskCreateTopic() || TaskCancelTopic() || TaskNoteTopic() || TaskDoneTopic() => Icons.schedule_rounded,
        SpacesTopic() || ClassroomsTopic() => Icons.meeting_room_outlined,
        HallSearchTopic() || HallStatusTopic() || HallFillTopic() || HallSubmitTopic() => Icons.assignment_outlined,
        SpaceBookTopic() => Icons.event_available_outlined,
        BookingCancelTopic() => Icons.event_busy_outlined,
        AskTopic() => Icons.help_outline_rounded,
        MemorySaveTopic() || MemorySearchTopic() || MemoryDeleteTopic() => Icons.bookmark_border_rounded,
        ConversationSearchTopic() => Icons.history_rounded,
        MailSearchTopic() => Icons.search_rounded,
        MailReadTopic() => Icons.mail_outline_rounded,
        MailDraftTopic() => Icons.edit_note_rounded,
        ArchivedTopic() || SpeechTopic() || UnknownTopic() => Icons.more_horiz_rounded,
      };
}

/// 一步的内容：这一步做了什么，下面是结果。搜索的结果列前三条，读过的网页带来源号。
class _StepBody extends StatelessWidget {
  const _StepBody({required this.step, required this.live, required this.citations, this.onRetry});

  final StepView step;

  /// 没查到、能重取的一步：原因后面给「重试」。
  final VoidCallback? onRetry;

  /// 正在做的这一步：标题上扫光。
  final bool live;
  final Citations? citations;

  /// 搜索下面最多列几条结果。
  static const _hits = 3;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final title = stepDone(l10n, step.topic);
    final output = step.run?.output;
    final hits = (step.topic is CampusSearchTopic || step.topic is WebSearchTopic || step.topic is MailSearchTopic) && output != null
        ? [
            for (final MapEntry(:key, :value) in output.items.entries)
              if (value is NoticeItem || value is PageItem || value is MailItem) (key, value),
          ]
        : const <(String, ViewItem)>[];
    final read = step.topic is CampusReadTopic ? _readId(step) : null;
    final readNumber = read == null ? null : citations?.number(read);
    final meta = step.failed ? stepFailure(l10n, step) : (hits.isEmpty ? stepSummary(l10n, step) : null);
    final metaStyle = t.rowMeta.copyWith(color: step.failed ? c.warning : c.textSecondary);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (live)
          RucShimmerText(title, style: t.rowMeta, base: c.textTertiary, highlight: c.textPrimary)
        else
          Text.rich(
            TextSpan(children: [
              TextSpan(text: title),
              if (readNumber != null)
                WidgetSpan(alignment: PlaceholderAlignment.middle, child: CiteMark(number: readNumber)),
            ]),
            style: t.rowMeta.copyWith(color: step.failed ? c.warning : c.textPrimary),
          ),
        // Python 第一次用到时要下载，等得久，写出到哪了。
        if (live && step.topic is FileTopic)
          ValueListenableBuilder(
            valueListenable: Python.shared.downloading,
            builder: (_, at, _) => at == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(l10n.assistantPythonDownloading((at * 100).floor()), style: metaStyle),
                  ),
          ),
        // 授权关拦下了这一步：警示色写原因。放行的不写。
        if (step.run?.auth case final AuthNote note)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(authNote(l10n, note), style: t.rowMeta.copyWith(color: c.warning)),
          ),
        if (meta != null && (onRetry == null && !step.retrying))
          Padding(padding: const EdgeInsets.only(top: 2), child: Text(meta, style: metaStyle))
        else if (meta != null)
          // 原因与「重试」同一行；重试途中换成转圈。
          Row(
            children: [
              Expanded(child: Text(meta, style: metaStyle)),
              if (step.retrying)
                const Padding(padding: EdgeInsets.symmetric(horizontal: Gap.m), child: RucDelayedSpinner(size: 14))
              else
                RucTextButton(label: l10n.actionRetry, onPressed: onRetry!),
            ],
          ),
        for (final (id, item) in hits.take(_hits))
          Padding(
            padding: const EdgeInsets.only(top: Gap.xs),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _hitTitle(item),
                    style: t.rowMeta.copyWith(color: c.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (citations?.number(id) case final int n) CiteMark(number: n),
              ],
            ),
          ),
        if (hits.length > _hits)
          Padding(
            padding: const EdgeInsets.only(top: Gap.xs),
            child: Text(l10n.assistantTraceMore(hits.length - _hits), style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
      ],
    );
  }

  static String _hitTitle(ViewItem item) => switch (item) {
        NoticeItem(:final notice) => notice.title,
        PageItem(:final page) => page.title,
        MailItem(:final mail) => mail.subject,
        _ => '',
      };
}

/// 默认最多三行的一段字，点一下看全文：思考与正文开头那句话都用它。
class _Folded extends StatefulWidget {
  const _Folded({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_Folded> createState() => _FoldedState();
}

class _FoldedState extends State<_Folded> {
  bool _full = false;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        expanded: _full,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _full = !_full),
          child: AnimatedSize(
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            alignment: Alignment.topCenter,
            child: Text(
              widget.text,
              style: widget.style,
              maxLines: _full ? null : 3,
              overflow: _full ? TextOverflow.visible : TextOverflow.ellipsis,
            ),
          ),
        ),
      );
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
